require "test_helper"

class BillingSchemaReconstructionTest < ActiveSupport::TestCase
  self.fixture_table_names = []

  class AdminConnection < ActiveRecord::Base
    self.abstract_class = true
  end

  test "normal schema load restores all billing guards" do
    skip "Requires the isolated schema reconstruction runner" unless ENV["BILLING_SCHEMA_REBUILT"] == "1"

    assert_nothing_raised { BillingWorkflow.send(:require_database_guards!) }
    assert_not BillingIssuer.columns_hash.fetch("shop_id").null
    guards = ActiveRecord::Base.connection.select_value(<<~SQL).to_i
      SELECT count(*) FROM pg_catalog.pg_trigger t
      JOIN pg_catalog.pg_class c ON c.oid = t.tgrelid
      WHERE NOT t.tgisinternal AND t.tgenabled IN ('O', 'A')
        AND pg_catalog.pg_table_is_visible(c.oid)
        AND t.tgname IN ('billing_documents_immutable', 'billing_document_deliveries_immutable',
          'billing_invoice_lines_immutable', 'billing_credit_lines_immutable', 'billing_issuer_identity_immutable',
          'billing_invoice_fees_immutable', 'billing_credit_fees_immutable',
          'billing_accounting_period_history', 'delivery_note_buyer_attribution_guard')
    SQL
    assert_equal 9, guards
    history = ActiveRecord::Base.connection.select_one(<<~SQL)
      SELECT p.prosecdef, pg_catalog.pg_get_userbyid(p.proowner) AS owner
      FROM pg_catalog.pg_proc p
      JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname = 'billing_accounting_period_history'
    SQL
    assert history.fetch("prosecdef")
    assert_equal "billing_history_writer", history.fetch("owner")
    refute ActiveRecord::Base.connection.select_value(<<~SQL)
      SELECT convalidated FROM pg_catalog.pg_constraint WHERE conname = 'billing_document_issued_on'
    SQL
  end

  test "delivery barrier guards and effective application privileges survive reconstruction" do
    with_isolated_barrier_connection do |connection|
      assert BillingDeliveryBarrier.require_guards!(connection:)
      assert connection.select_value("SELECT public.billing_delivery_barrier_guards_valid()")
      refute connection.select_value(<<~SQL)
        SELECT pg_catalog.has_table_privilege(current_user, 'public.billing_delivery_barrier_events', 'INSERT')
          OR pg_catalog.has_any_column_privilege(current_user, 'public.billing_delivery_barrier_events', 'INSERT')
          OR pg_catalog.has_sequence_privilege(current_user, 'public.billing_delivery_barrier_events_id_seq', 'USAGE')
          OR pg_catalog.has_function_privilege(current_user, 'public.record_billing_delivery_barrier_event()', 'EXECUTE')
      SQL
      assert_sql_rejected(connection, "42501") do
        connection.execute(<<~SQL)
          INSERT INTO public.billing_delivery_barrier_events
            (shop_id, billing_email_delivery_id, event_type, created_at)
          VALUES (1, 1, 'created', CURRENT_TIMESTAMP)
        SQL
      end
      assert_sql_rejected(connection, "42501") do
        connection.execute("TRUNCATE public.billing_delivery_barrier_events")
      end
    end
  end

  test "test schema refuses non test or unapproved environments before changes" do
    with_isolated_barrier_connection do |connection|
      before = connection.select_value("SELECT count(*) FROM pg_catalog.pg_class WHERE relnamespace = 'public'::regnamespace")
      previous = ENV["BILLING_ISOLATED_TEST"]
      previous_environment = Rails.env
      begin
        ENV["BILLING_ISOLATED_TEST"] = "0"
        assert_raises(RuntimeError) { load Rails.root.join("db/billing_test_schema.rb") }
        ENV["BILLING_ISOLATED_TEST"] = previous
        Rails.env = "production"
        assert_raises(RuntimeError) { load Rails.root.join("db/billing_test_schema.rb") }
      ensure
        ENV["BILLING_ISOLATED_TEST"] = previous
        Rails.env = previous_environment
      end
      error = assert_raises(RuntimeError) { load Rails.root.join("db/billing_test_schema.rb") }
      assert_equal "Billing test schema requires an empty public schema", error.message
      assert_equal before, connection.select_value("SELECT count(*) FROM pg_catalog.pg_class WHERE relnamespace = 'public'::regnamespace")
    end
  end

  test "reconstructed email guards reject mutation and mismatched delivery identity" do
    with_isolated_barrier_connection do |connection|
      attributes = barrier_delivery_attributes(connection)
      delivery_id = insert_sql_row(connection, "billing_email_deliveries", attributes)
      other_contact_id = insert_sql_row(connection, "professional_contacts",
        shop_id: attributes.fetch(:shop_id), professional_customer_id: attributes.fetch(:professional_customer_id),
        name: "Other synthetic contact", email_address: "other@example.test", functions: "{billing}")
      consent_id = connection.select_value(<<~SQL)
        INSERT INTO public.billing_email_consent_events
          (shop_id, professional_customer_id, professional_contact_id, recipient_digest, document_scope,
           event_type, effective_at, recorded_by_id, request_key, created_at)
        VALUES (#{attributes.fetch(:shop_id)}, #{attributes.fetch(:professional_customer_id)},
          #{attributes.fetch(:professional_contact_id)}, '#{"a" * 64}', 'invoice', 'withdrawn',
          CURRENT_TIMESTAMP, #{attributes.fetch(:actor_id)}, #{connection.quote(SecureRandom.uuid)}, CURRENT_TIMESTAMP)
        RETURNING id
      SQL
      evaluation_values = <<~SQL.squish
        #{attributes.fetch(:shop_id)}, #{attributes.fetch(:billing_document_id)}, #{delivery_id},
        #{attributes.fetch(:professional_customer_id)}, %<contact_id>s, '#{"a" * 64}',
        'request', 'blocked', 'synthetic', 'test', CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
      SQL
      evaluation_insert = <<~SQL
        INSERT INTO public.billing_email_channel_evaluations
          (shop_id, billing_document_id, billing_email_delivery_id, professional_customer_id,
           professional_contact_id, recipient_digest, stage, decision, reason_code, policy_version, evaluated_at, created_at)
        VALUES (#{evaluation_values})
        RETURNING id
      SQL
      assert_sql_rejected(connection, "23503") do
        connection.select_value(format(evaluation_insert, contact_id: other_contact_id))
      end
      evaluation_id = connection.select_value(format(evaluation_insert, contact_id: attributes.fetch(:professional_contact_id)))
      {
        "billing_email_consent_events" => consent_id,
        "billing_email_channel_evaluations" => evaluation_id
      }.each do |table, id|
        assert_sql_rejected(connection, "55000") { connection.execute("UPDATE public.#{table} SET created_at = created_at WHERE id = #{id}") }
        assert_sql_rejected(connection, "55000") { connection.execute("DELETE FROM public.#{table} WHERE id = #{id}") }
      end
    end
  end

  test "schema dump rejects missing disabled or altered email guards" do
    with_isolated_schema_admin do |connection|
      BillingSchemaDumper::EMAIL_CONSENT_GUARDS.each do |name, (table, _function, _type)|
        [ "DROP TRIGGER #{name} ON public.#{table}", "ALTER TABLE public.#{table} DISABLE TRIGGER #{name}" ].each do |sql|
          connection.transaction(requires_new: true) do
            connection.execute(sql)
            error = assert_raises(RuntimeError) { ActiveRecord::SchemaDumper.dump(AdminConnection.connection_pool, StringIO.new) }
            assert_includes error.message, "Missing or invalid billing email database guard"
            raise ActiveRecord::Rollback
          end
        end
      end
      %w[prevent_billing_record_mutation validate_billing_email_channel_evaluation_identity].each do |function|
        connection.transaction(requires_new: true) do
          connection.execute(<<~SQL)
            CREATE OR REPLACE FUNCTION public.#{function}()
            RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RETURN NEW; END; $$
          SQL
          error = assert_raises(RuntimeError) { ActiveRecord::SchemaDumper.dump(AdminConnection.connection_pool, StringIO.new) }
          assert_includes error.message, "Missing or invalid billing email database guard"
          raise ActiveRecord::Rollback
        end
      end
      dump = StringIO.new
      ActiveRecord::SchemaDumper.dump(AdminConnection.connection_pool, dump)
      assert_operator dump.string.index("BillingIsolatedSchemaGuard.verify!"), :<, dump.string.index("ActiveRecord::Schema[")
      BillingSchemaDumper::EMAIL_CONSENT_GUARDS.each_key { |name| assert_includes dump.string, "CREATE TRIGGER #{name}" }
    end
  end

  test "reconstructed email tables match the consent migration" do
    with_isolated_schema_admin do |connection|
      before = email_schema_definitions(connection)
      connection.transaction(requires_new: true) do
        connection.execute("DROP TABLE public.billing_email_channel_evaluations")
        connection.execute("DROP TABLE public.billing_email_consent_events")
        connection.execute("DROP FUNCTION public.validate_billing_email_channel_evaluation_identity()")
        load Rails.root.join("db/migrate/20261216130000_create_billing_email_consent_and_evaluations.rb")
        CreateBillingEmailConsentAndEvaluations.new.exec_migration(connection, :up)
        assert_equal before, email_schema_definitions(connection)
        raise ActiveRecord::Rollback
      end
    end
  end

  test "delivery barrier migration refuses operation outside the isolated test guard" do
    with_isolated_barrier_connection do
      load Rails.root.join("db/migrate/20261217100000_create_billing_delivery_barrier_events.rb")
      previous = ENV["BILLING_ISOLATED_TEST"]
      begin
        ENV["BILLING_ISOLATED_TEST"] = "0"
        error = assert_raises(RuntimeError) { CreateBillingDeliveryBarrierEvents.new.up }
        assert_equal "Billing delivery barriers may only be migrated by the isolated test runner", error.message
      ensure
        ENV["BILLING_ISOLATED_TEST"] = previous
      end
    end
  end

  test "delivery barrier SQL preserves attempt timestamps and makes review blocking terminal" do
    with_isolated_barrier_connection do |connection|
      connection.execute(<<~SQL)
        CREATE TEMPORARY TABLE billing_barrier_state_probe (
          id bigint, shop_id bigint, status text, last_error_code text, attempted_at timestamp
        ) ON COMMIT DROP;
        CREATE TRIGGER billing_barrier_state_probe_guard
          BEFORE UPDATE ON billing_barrier_state_probe
          FOR EACH ROW EXECUTE FUNCTION public.guard_billing_delivery_barrier_state();
        INSERT INTO billing_barrier_state_probe VALUES
          (1, 1, 'simulated_unknown', NULL, '2026-12-17 09:00:00'),
          (2, 1, 'pending', NULL, NULL);
      SQL
      assert_sql_rejected(connection, "23514") do
        connection.execute("UPDATE billing_barrier_state_probe SET attempted_at = NULL WHERE id = 1")
      end
      assert_sql_rejected(connection, "23514") do
        connection.execute("UPDATE billing_barrier_state_probe SET attempted_at = attempted_at + interval '1 second' WHERE id = 1")
      end
      connection.execute(<<~SQL)
        UPDATE billing_barrier_state_probe
        SET status = 'blocked', last_error_code = 'eligibility:review_required' WHERE id = 2
      SQL
      %w[pending simulating simulated_accepted simulated_unknown simulated_failed].each do |status|
        assert_sql_rejected(connection, "23514") do
          connection.execute("UPDATE billing_barrier_state_probe SET status = #{connection.quote(status)} WHERE id = 2")
        end
      end
      assert_sql_rejected(connection, "23514") do
        connection.execute("UPDATE billing_barrier_state_probe SET last_error_code = NULL WHERE id = 2")
      end
      assert_sql_rejected(connection, "23514") do
        connection.execute("UPDATE billing_barrier_state_probe SET attempted_at = CURRENT_TIMESTAMP WHERE id = 2")
      end
      assert_sql_rejected(connection, "23514") do
        connection.execute("UPDATE billing_barrier_state_probe SET shop_id = 2 WHERE id = 2")
      end
      connection.execute("UPDATE billing_barrier_state_probe SET status = status")
    end
  end

  test "delivery barrier SQL rejects forged events and all mutations even with table write access" do
    with_isolated_barrier_connection do |connection|
      connection.execute(<<~SQL)
        CREATE TEMPORARY TABLE billing_barrier_event_probe (id bigint) ON COMMIT DROP;
        INSERT INTO billing_barrier_event_probe VALUES (1);
        CREATE TRIGGER billing_barrier_event_probe_guard
          BEFORE INSERT OR UPDATE OR DELETE ON billing_barrier_event_probe
          FOR EACH ROW EXECUTE FUNCTION public.guard_billing_delivery_barrier_event();
        CREATE TRIGGER billing_barrier_event_probe_no_truncate
          BEFORE TRUNCATE ON billing_barrier_event_probe
          FOR EACH STATEMENT EXECUTE FUNCTION public.guard_billing_delivery_barrier_event();
      SQL
      assert_sql_rejected(connection, "42501") do
        connection.execute("INSERT INTO billing_barrier_event_probe VALUES (2)")
      end
      [
        "UPDATE billing_barrier_event_probe SET id = 2",
        "DELETE FROM billing_barrier_event_probe",
        "TRUNCATE billing_barrier_event_probe"
      ].each do |sql|
        assert_sql_rejected(connection, "55000") { connection.execute(sql) }
      end
    end
  end

  test "delivery barrier proofs are transactional and never inferred from an unmonitored insertion" do
    with_isolated_barrier_connection do |connection|
      attributes = barrier_delivery_attributes(connection)
      delivery_id = insert_sql_row(connection, "billing_email_deliveries", attributes)
      assert_equal [ "created" ], barrier_event_types(connection, delivery_id)
      connection.execute(<<~SQL)
        UPDATE public.billing_email_deliveries
        SET status = 'blocked', last_error_code = 'eligibility:review_required' WHERE id = #{delivery_id}
      SQL
      assert_equal %w[blocked_before_attempt created], barrier_event_types(connection, delivery_id)
      connection.execute("UPDATE public.billing_email_deliveries SET status = status WHERE id = #{delivery_id}")
      assert_equal 2, barrier_event_types(connection, delivery_id).size

      historical_id = insert_sql_row(connection, "billing_email_deliveries",
        attributes.merge(request_key: SecureRandom.uuid, correlation_id: SecureRandom.uuid, status: "simulated_unknown"))
      assert_empty barrier_event_types(connection, historical_id)
      connection.execute("UPDATE public.billing_email_deliveries SET status = 'pending' WHERE id = #{historical_id}")
      connection.execute(<<~SQL)
        UPDATE public.billing_email_deliveries
        SET status = 'blocked', last_error_code = 'eligibility:review_required' WHERE id = #{historical_id}
      SQL
      assert_empty barrier_event_types(connection, historical_id)
      assert_sql_rejected(connection, "23514") do
        connection.execute("UPDATE public.billing_email_deliveries SET status = 'pending' WHERE id = #{historical_id}")
      end

      attempted_id = insert_sql_row(connection, "billing_email_deliveries",
        attributes.merge(request_key: SecureRandom.uuid, correlation_id: SecureRandom.uuid, attempted_at: Time.current))
      assert_empty barrier_event_types(connection, attempted_id)

      rolled_back_id = nil
      connection.transaction(requires_new: true) do
        rolled_back_id = insert_sql_row(connection, "billing_email_deliveries",
          attributes.merge(request_key: SecureRandom.uuid, correlation_id: SecureRandom.uuid))
        connection.execute(<<~SQL)
          UPDATE public.billing_email_deliveries
          SET status = 'blocked', last_error_code = 'eligibility:review_required' WHERE id = #{rolled_back_id}
        SQL
        assert_equal 2, barrier_event_types(connection, rolled_back_id).size
        raise ActiveRecord::Rollback
      end
      assert_empty barrier_event_types(connection, rolled_back_id)
      assert_nil connection.select_value("SELECT id FROM public.billing_email_deliveries WHERE id = #{rolled_back_id}")
    end
  end

  test "monitored delivery identity and pending exit cannot be rewritten while session revocation remains possible" do
    with_isolated_barrier_connection do |connection|
      attributes = barrier_delivery_attributes(connection)
      delivery_id = insert_sql_row(connection, "billing_email_deliveries", attributes)
      %w[simulating simulated_accepted simulated_unknown simulated_failed].each do |status|
        assert_sql_rejected(connection, "23514") do
          connection.execute("UPDATE public.billing_email_deliveries SET status = #{connection.quote(status)} WHERE id = #{delivery_id}")
        end
      end
      {
        request_key: SecureRandom.uuid, correlation_id: SecureRandom.uuid, recipient_digest: "b" * 64,
        shop_context_version: 2, recipient_confirmed_at: 1.day.ago
      }.each do |column, value|
        assert_sql_rejected(connection, "23514") do
          connection.execute("UPDATE public.billing_email_deliveries SET #{column} = #{connection.quote(value)} WHERE id = #{delivery_id}")
        end
      end
      connection.execute("UPDATE public.billing_email_deliveries SET eligibility = '{\"changed\":true}' WHERE id = #{delivery_id}")
      connection.execute("DELETE FROM public.sessions WHERE id = #{attributes.fetch(:request_session_id)}")
      assert_nil connection.select_value("SELECT request_session_id FROM public.billing_email_deliveries WHERE id = #{delivery_id}")
      replacement_session = insert_sql_row(connection, "sessions", user_id: attributes.fetch(:actor_id))
      assert_sql_rejected(connection, "23514") do
        connection.execute("UPDATE public.billing_email_deliveries SET request_session_id = #{replacement_session} WHERE id = #{delivery_id}")
      end
      connection.execute("UPDATE public.billing_email_deliveries SET status = 'blocked', last_error_code = 'other' WHERE id = #{delivery_id}")
      assert_sql_rejected(connection, "23514") do
        connection.execute("UPDATE public.billing_email_deliveries SET status = 'pending' WHERE id = #{delivery_id}")
      end
      assert_equal [ "created" ], barrier_event_types(connection, delivery_id)
    end
  end

  test "delivery barrier fails closed on a direct application grant despite revocation from public" do
    with_isolated_barrier_connection(transactional: false) do |connection|
      skip "Requires the isolated runner admin trigger option" unless ENV["BILLING_TEST_ADMIN_URL"].present?

      application_role = connection.quote_column_name(connection.select_value("SELECT current_user"))
      admin = PG.connect(ENV.fetch("BILLING_TEST_ADMIN_URL"))
      granted = false
      begin
        assert_equal "t", admin.exec(<<~SQL).getvalue(0, 0)
          SELECT current_database() = 'isolated_billing_test'
            AND pg_catalog.current_setting('listen_addresses') = ''
            AND pg_catalog.inet_server_addr() IS NULL
        SQL
        admin.exec("GRANT INSERT ON public.billing_delivery_barrier_events TO #{application_role}")
        granted = true
        admin.exec("REVOKE INSERT ON public.billing_delivery_barrier_events FROM PUBLIC")
        refute connection.select_value("SELECT public.billing_delivery_barrier_guards_valid()")
        assert_raises(BillingDeliveryBarrier::Invalid) { BillingDeliveryBarrier.require_guards!(connection:) }
        assert_sql_rejected(connection, "42501") do
          connection.execute(<<~SQL)
            INSERT INTO public.billing_delivery_barrier_events
              (id, shop_id, billing_email_delivery_id, event_type, created_at)
            VALUES (-1, 1, 1, 'created', CURRENT_TIMESTAMP)
          SQL
        end
      ensure
        begin
          admin.exec("REVOKE INSERT ON public.billing_delivery_barrier_events FROM #{application_role}") if granted && !admin.finished?
        ensure
          admin.finish unless admin.finished?
        end
      end
      assert BillingDeliveryBarrier.require_guards!(connection:)
    end
  end

  private
    def with_isolated_schema_admin
      skip "Requires the isolated runner administrator" unless ENV["BILLING_TEST_ADMIN_URL"].present?

      AdminConnection.establish_connection(ENV.fetch("BILLING_TEST_ADMIN_URL"))
      established = true
      AdminConnection.connection_pool.with_connection do |connection|
        assert connection.select_value(<<~SQL)
          SELECT current_database() = 'isolated_billing_test'
            AND pg_catalog.current_setting('listen_addresses') = ''
            AND pg_catalog.inet_server_addr() IS NULL
        SQL
        yield connection
      end
    ensure
      AdminConnection.connection_pool.disconnect! if established
    end

    def email_schema_definitions(connection)
      connection.select_values(<<~SQL)
        SELECT 'column:' || c.relname || ':' || a.attname || ':' ||
          pg_catalog.format_type(a.atttypid, a.atttypmod) || ':' || a.attnotnull::text || ':' ||
          COALESCE(pg_catalog.pg_get_expr(d.adbin, d.adrelid), '')
        FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        JOIN pg_catalog.pg_attribute a ON a.attrelid = c.oid
        LEFT JOIN pg_catalog.pg_attrdef d ON d.adrelid = c.oid AND d.adnum = a.attnum
        WHERE n.nspname = 'public' AND c.relname IN ('billing_email_consent_events', 'billing_email_channel_evaluations')
          AND a.attnum > 0 AND NOT a.attisdropped
        UNION ALL
        SELECT 'constraint:' || c.relname || ':' || con.conname || ':' || pg_catalog.pg_get_constraintdef(con.oid)
        FROM pg_catalog.pg_constraint con JOIN pg_catalog.pg_class c ON c.oid = con.conrelid
        WHERE c.oid IN ('public.billing_email_consent_events'::regclass, 'public.billing_email_channel_evaluations'::regclass)
        UNION ALL
        SELECT 'index:' || tablename || ':' || indexname || ':' || indexdef
        FROM pg_catalog.pg_indexes
        WHERE schemaname = 'public' AND tablename IN ('billing_email_consent_events', 'billing_email_channel_evaluations')
        UNION ALL
        SELECT 'trigger:' || c.relname || ':' || pg_catalog.pg_get_triggerdef(t.oid)
        FROM pg_catalog.pg_trigger t JOIN pg_catalog.pg_class c ON c.oid = t.tgrelid
        WHERE c.oid IN ('public.billing_email_consent_events'::regclass, 'public.billing_email_channel_evaluations'::regclass)
          AND NOT t.tgisinternal
        UNION ALL
        SELECT 'function:' || pg_catalog.pg_get_functiondef('public.validate_billing_email_channel_evaluation_identity()'::regprocedure)
        ORDER BY 1
      SQL
    end

    def barrier_event_types(connection, delivery_id)
      connection.select_values(<<~SQL)
        SELECT event_type FROM public.billing_delivery_barrier_events
        WHERE billing_email_delivery_id = #{delivery_id} ORDER BY event_type
      SQL
    end

    def insert_sql_row(connection, table, attributes)
      values = { created_at: Time.current, updated_at: Time.current }.merge(attributes)
      columns = values.keys.map { |name| connection.quote_column_name(name) }.join(", ")
      literals = values.values.map { |value| connection.quote(value) }.join(", ")
      connection.select_value("INSERT INTO public.#{connection.quote_table_name(table)} (#{columns}) VALUES (#{literals}) RETURNING id")
    end

    def barrier_delivery_attributes(connection)
      user_id = insert_sql_row(connection, "users",
        email_address: "sql-barrier-#{SecureRandom.hex(8)}@example.test", password_digest: "unused")
      application_id = insert_sql_row(connection, "seller_applications", user_id:)
      shop_id = insert_sql_row(connection, "shops", user_id:, seller_application_id: application_id, name: "SQL barrier")
      customer_id = insert_sql_row(connection, "professional_customers", shop_id:, name: "SQL customer")
      contact_id = insert_sql_row(connection, "professional_contacts", shop_id:, professional_customer_id: customer_id,
        name: "SQL contact", email_address: "sql@example.test", functions: "{billing}")
      issuer_id = insert_sql_row(connection, "billing_issuers", shop_id:,
        legal_reference: SecureRandom.uuid, legal_identity: '{"name":"SQL issuer"}')
      insert_sql_row(connection, "billing_issuer_shops", shop_id:, billing_issuer_id: issuer_id)
      draft_id = insert_sql_row(connection, "invoice_drafts", shop_id:, professional_customer_id: customer_id,
        month: Date.current.beginning_of_month, preparation_key: SecureRandom.uuid)
      version_id = insert_sql_row(connection, "invoice_draft_versions", shop_id:, invoice_draft_id: draft_id,
        number: 1, generation_key: SecureRandom.uuid, snapshot: "{}")
      document_id = insert_sql_row(connection, "billing_documents", shop_id:, billing_issuer_id: issuer_id,
        invoice_draft_id: draft_id, invoice_draft_version_id: version_id, kind: "invoice",
        number: 1, request_key: SecureRandom.uuid, amount_cents: 100, snapshot: "{}", fiscal_snapshot: "{}",
        issuer_snapshot: "{}", legal_snapshot: "{}", issued_on: Date.current)
      file_id = connection.select_value(<<~SQL)
        INSERT INTO public.billing_document_files
          (shop_id, billing_document_id, kind, media_type, content, byte_size, sha256, created_at)
        VALUES (#{shop_id}, #{document_id}, 'synthetic_original_pdf', 'application/pdf', 'x', 1,
          '#{Digest::SHA256.hexdigest("x")}', CURRENT_TIMESTAMP) RETURNING id
      SQL
      session_id = insert_sql_row(connection, "sessions", user_id:)
      {
        shop_id:, billing_document_id: document_id, billing_document_file_id: file_id,
        professional_customer_id: customer_id, professional_contact_id: contact_id, actor_id: user_id,
        request_key: SecureRandom.uuid, recipient_digest: "a" * 64, eligibility: "{}",
        request_session_id: session_id, shop_context_version: 1,
        recipient_confirmed_at: Time.current, correlation_id: SecureRandom.uuid
      }
    end

    def with_isolated_barrier_connection(transactional: true)
      skip "Requires the isolated billing runner" unless ENV["BILLING_ISOLATED_TEST"] == "1"

      ActiveRecord::Base.connection_pool.with_connection do |connection|
        assert_equal "isolated_billing_test", connection.select_value("SELECT current_database()")
        connection.uncached do
          if transactional
            connection.transaction do
              yield connection
              raise ActiveRecord::Rollback
            end
          else
            yield connection
          end
        end
      end
    end

    def assert_sql_rejected(connection, sqlstate)
      error = assert_raises(ActiveRecord::StatementInvalid) do
        connection.transaction(requires_new: true) { yield }
      end
      assert_equal sqlstate, error.cause.result.error_field(PG::Result::PG_DIAG_SQLSTATE)
    end
end
