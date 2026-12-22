unless ENV["RAILS_ENV"] == "test" && ENV["BILLING_ISOLATED_TEST"] == "1" &&
    ENV["BILLING_HISTORICAL_AUDIT_TEST"] == "1"
  raise "Historical audit tests require the explicit disposable isolated runner"
end

require_relative "billing_workflow_test"
require "timeout"

class BillingHistoricalAuditAnnexTest < BillingWorkflowFixtures
  parallelize(workers: 1)

  class AdminConnection < ActiveRecord::Base
    self.abstract_class = true
  end

  def setup
    super
    AdminConnection.establish_connection(ENV.fetch("HISTORICAL_AUDIT_ADMIN_URL"))
    context do
      @invoice = BillingDocument.create!(
        shop: @shop, billing_issuer: @issuer, invoice_draft: @scenario.fetch(:draft),
        invoice_draft_version: @scenario.fetch(:version), kind: "invoice", number: @issuer.next_number,
        request_key: SecureRandom.uuid, amount_cents: 120, snapshot: { "synthetic" => true },
        fiscal_snapshot: { "synthetic" => true }, issuer_snapshot: { "synthetic" => true },
        legal_snapshot: { "version" => 1, "synthetic" => true }, issued_on: Date.new(2020, 1, 1)
      )
      @scenario.fetch(:notes).each do |note|
        BillingDocumentDelivery.create!(shop: @shop, billing_document: @invoice, delivery_note: note)
      end
    end
  end

  def teardown
    AdminConnection.connection_pool.disconnect!
    super
  end

  test "records synthetic evidence, replays, approves and reblocks without changing the historical document" do
    context do
      original = @invoice.reload.attributes
      number = @issuer.reload.next_number
      documents = BillingDocument.count
      key = SecureRandom.uuid
      audit_case = create_case(key:)
      assert_equal audit_case.id, create_case(key:).id
      assert_raises(BillingHistoricalAuditAnnex::Conflict) { create_case }
      assert_equal :blocked, status(audit_case)

      evidence_key = SecureRandom.uuid
      order = record(audit_case, "evidence_recorded", evidence_payload("SYNTHETIC_ORDER"), key: evidence_key)
      assert_equal order.id, record(audit_case, "evidence_recorded", evidence_payload("SYNTHETIC_ORDER"),
        key: evidence_key).id
      assert_raises(BillingHistoricalAuditAnnex::Conflict) do
        record(audit_case, "evidence_recorded", evidence_payload("SYNTHETIC_DELIVERY"), key: evidence_key)
      end
      delivery = record(audit_case, "evidence_recorded", evidence_payload("SYNTHETIC_DELIVERY"))
      decision = record(audit_case, "evidence_recorded", evidence_payload("SYNTHETIC_DECISION"))
      approval_key = SecureRandom.uuid
      approval = approve(audit_case, [ order, delivery, decision ], expected: decision.event_no, key: approval_key)
      assert_equal :synthetic_approved_for_review, status(audit_case)
      assert_equal '{"validator_name":"SYNTHETIC_ACCOUNTANT"}', approval.protected_details
      raw = ActiveRecord::Base.connection.select_value(
        "SELECT protected_details FROM public.billing_historical_audit_events WHERE id = #{approval.id}"
      )
      assert_not_includes raw, "SYNTHETIC_ACCOUNTANT"
      record(audit_case, "blocked", { "version" => 1, "blocker_codes" => [ "tax_uncertain" ] })
      assert_equal :blocked, status(audit_case)
      assert_equal approval.id, approve(audit_case, [ order, delivery, decision ], expected: decision.event_no, key: approval_key).id
      assert_equal :blocked, status(audit_case)
      assert_equal [ 1, 2, 3, 4, 5 ], audit_case.events.order(:event_no).pluck(:event_no)
      assert_equal original, @invoice.reload.attributes
      assert_equal number, @issuer.reload.next_number
      assert_equal documents, BillingDocument.count
    end
  end

  test "rejects inaccessible synthetic evidence, missing identity and closed partial credit cases" do
    context do
      audit_case = create_case
      assert_raises(BillingHistoricalAuditAnnex::Invalid) do
        record(audit_case, "evidence_recorded", { "version" => 1, "reference" => "unknown",
          "evidence_kind" => "order" })
      end
      order = record(audit_case, "evidence_recorded", evidence_payload("SYNTHETIC_ORDER"))
      delivery = record(audit_case, "evidence_recorded", evidence_payload("SYNTHETIC_DELIVERY"))
      decision = record(audit_case, "evidence_recorded", evidence_payload("SYNTHETIC_DECISION"))
      assert_raises(BillingHistoricalAuditAnnex::Invalid) do
        approve(audit_case, [ order, decision ], expected: decision.event_no)
      end
      assert_raises(BillingHistoricalAuditAnnex::Invalid) do
        approve(audit_case, [ order, delivery, decision ], expected: decision.event_no, details: "SYNTHETIC_OTHER")
      end
      assert_raises(BillingHistoricalAuditAnnex::Invalid) do
        approve(audit_case, [ order, delivery, decision ], expected: decision.event_no, customer_id: nil)
      end
      blocker = record(audit_case, "blocked", { "version" => 1, "blocker_codes" => [ "partial_credit" ] })
      assert_raises(BillingHistoricalAuditAnnex::Invalid) do
        approve(audit_case, [ order, delivery, decision ], expected: blocker.event_no)
      end
      assert_equal :blocked, status(audit_case)
      assert_equal 4, audit_case.events.count
    end
  end

  test "rejects malformed or future validation input before writing" do
    context do
      audit_case = create_case
      [
        { "version" => 1.0, "reference" => "SYNTHETIC_ORDER", "evidence_kind" => "order" },
        { "version" => 1, "reference" => "SYNTHETIC_ORDER", "evidence_kind" => "order", "verified" => true }
      ].each do |payload|
        assert_raises(BillingHistoricalAuditAnnex::Invalid) { record(audit_case, "evidence_recorded", payload) }
      end
      assert_raises(BillingHistoricalAuditAnnex::Invalid) do
        BillingHistoricalAuditAnnex.record!(actor: @seller, case_id: audit_case.id, request_key: SecureRandom.uuid,
          event_type: "approval_recorded", professional_customer_id: @customer.id,
          payload: { "version" => 1, "validator_role" => "accountant", "validation_date" => Date.tomorrow.iso8601,
            "decision_reference" => "SYNTHETIC_DECISION", "evidence_event_ids" => [ "1" ] })
      end
      assert_equal 0, audit_case.events.count
    end
  end

  test "database rejects duplicate keys, invalid types and oversized payloads" do
    context do
      key = SecureRandom.uuid
      audit_case = create_case(key:)
      assert_raises(ActiveRecord::StatementInvalid) { sql_case(@invoice) }
      event = record(audit_case, "evidence_recorded", evidence_payload("SYNTHETIC_ORDER"), key:)
      assert_raises(ActiveRecord::StatementInvalid) do
        sql_event(audit_case.id, "blocked", { "version" => 1, "blocker_codes" => [ "no_evidence" ] }, key:)
      end
      assert_raises(ActiveRecord::StatementInvalid) { sql_event(audit_case.id, "unknown", {}) }
      assert_raises(ActiveRecord::StatementInvalid) { sql_event(audit_case.id, "blocked", { "data" => "x" * 8193 }) }
      assert_equal [ event.id ], audit_case.events.pluck(:id)
    end
  end

  test "refuses cross tenant and revoked session access before writes and replay" do
    context do
      key = SecureRandom.uuid
      audit_case = create_case(key:)
      event = record(audit_case, "evidence_recorded", evidence_payload("SYNTHETIC_ORDER"), key:)
      other_seller = User.create!(email_address: "audit-other-#{SecureRandom.hex(6)}@example.test",
        password: "password", email_verified_at: Time.current, seller: true)
      application = SellerApplication.create!(user: other_seller, status: "accepted")
      other_shop = Shop.create!(user: other_seller, seller_application: application, name: "Synthetic other shop")
      other_session = other_seller.sessions.create!(selected_shop_id: other_shop.id, shop_context_version: 1)
      other_customer = ActsAsTenant.with_tenant(other_shop) { ProfessionalCustomer.create!(name: "Synthetic other customer") }
      assert_raises(ActiveRecord::StatementInvalid) do
        ActiveRecord::Base.connection.select_value(sql_event_statement(audit_case.id, "blocked",
          { "version" => 1, "blocker_codes" => [ "no_evidence" ] }, shop_id: other_shop.id))
      end
      assert_raises(ActiveRecord::StatementInvalid) do
        ActiveRecord::Base.connection.select_value(sql_event_statement(audit_case.id, "blocked",
          { "version" => 1, "blocker_codes" => [ "no_evidence" ] }, customer_id: other_customer.id))
      end
      ActsAsTenant.with_tenant(other_shop) do
        Current.set(session: other_session) do
          assert_raises(Pundit::NotAuthorizedError) { status(audit_case, actor: other_seller) }
        end
      end
      Session.find(@scenario.fetch(:session).id).destroy!
      assert_raises(Pundit::NotAuthorizedError) do
        record(audit_case, "evidence_recorded", evidence_payload("SYNTHETIC_ORDER"), key:)
      end
      assert_equal [ event.id ], audit_case.events.pluck(:id)
    end
  end

  test "a version two case without an identified customer stays blocked" do
    context do
      invoice = extra_invoice
      source = @scenario.fetch(:notes).first
      original_order = source.order
      order_attributes = original_order.attributes.except("id", "created_at", "updated_at")
      order_attributes["submission_key"] = SecureRandom.uuid
      order_attributes["professional_customer_id"] = nil
      order_id = Order.insert_all!([ order_attributes ]).rows.first.first
      event_attributes = source.order_event.attributes.except("id", "created_at", "updated_at")
      event_attributes["order_id"] = order_id
      event_attributes["idempotency_key"] = SecureRandom.uuid
      event_id = OrderEvent.insert_all!([ event_attributes ]).rows.first.first
      note = DeliveryNote.create!(shop: @shop, order_id:, order_event_id: event_id, professional_customer_id: nil,
        delivered_at: Time.current, snapshot: { "synthetic" => true })
      BillingDocumentDelivery.create!(shop: @shop, billing_document: invoice, delivery_note: note)
      audit_case = BillingHistoricalAuditAnnex.create_case!(actor: @seller, invoice_id: invoice.id, request_key: SecureRandom.uuid)
      order = record(audit_case, "evidence_recorded", evidence_payload("SYNTHETIC_ORDER"))
      delivery = record(audit_case, "evidence_recorded", evidence_payload("SYNTHETIC_DELIVERY"))
      decision = record(audit_case, "evidence_recorded", evidence_payload("SYNTHETIC_DECISION"))
      assert_raises(BillingHistoricalAuditAnnex::Invalid) { approve(audit_case, [ order, delivery, decision ], expected: decision.event_no) }
      assert_equal :blocked, status(audit_case)
      assert_nil note.professional_customer_id
      assert_equal 2, invoice.reload.legal_snapshot["version"]
    end
  end

  test "database rejects evidence from another case, malformed lists and non read committed isolation" do
    context do
      audit_case = create_case
      order = record(audit_case, "evidence_recorded", evidence_payload("SYNTHETIC_ORDER"))
      other_invoice = extra_invoice
      other_case = sql_case(other_invoice)
      foreign = sql_event(other_case, "evidence_recorded", evidence_payload("SYNTHETIC_DELIVERY"))
      [
        [], [ foreign.to_s ], [ order.id.to_s, order.id.to_s ], [ "01" ],
        [ "9223372036854775808" ], [ 1 ], [ "999999999999" ]
      ].each do |ids|
        assert_raises(ActiveRecord::StatementInvalid) { sql_approval(audit_case.id, ids) }
      end
      blocker_id = sql_event(audit_case.id, "blocked", { "version" => 1, "blocker_codes" => [ "no_evidence" ] })
      assert_raises(ActiveRecord::StatementInvalid) { sql_approval(audit_case.id, [ blocker_id.to_s ]) }
      assert_raises(ActiveRecord::StatementInvalid) do
        ActiveRecord::Base.connection.transaction(isolation: :repeatable_read) do
          sql_event(audit_case.id, "blocked", { "version" => 1, "blocker_codes" => [ "no_evidence" ] })
        end
      end
      assert_equal [ 1, 2 ], audit_case.events.order(:event_no).pluck(:event_no)
    end
  end

  test "append-only triggers and runtime guard reject mutation and tampered privileges" do
    context do
      audit_case = create_case
      event = record(audit_case, "evidence_recorded", evidence_payload("SYNTHETIC_ORDER"))
      admin = AdminConnection.connection
      {
        "billing_historical_audit_cases" => audit_case.id,
        "billing_historical_audit_events" => event.id
      }.each do |table, id|
        assert_raises(ActiveRecord::StatementInvalid) { ActiveRecord::Base.connection.execute("DELETE FROM public.#{table} WHERE id = #{id}") }
        statements = [
          "UPDATE public.#{table} SET request_key = request_key WHERE id = #{id}",
          "DELETE FROM public.#{table} WHERE id = #{id}",
          "TRUNCATE public.#{table} CASCADE"
        ]
        statements.each do |statement|
          error = assert_raises(ActiveRecord::StatementInvalid) { admin.execute(statement) }
          assert_includes error.message, "historical audit records are immutable"
        end
      end
      assert_equal 1, audit_case.events.count
      admin.execute("GRANT UPDATE ON public.billing_historical_audit_events TO billing_app")
      assert_raises(BillingHistoricalAuditGuard::Unavailable) { status(audit_case) }
    ensure
      admin&.execute("REVOKE UPDATE ON public.billing_historical_audit_events FROM billing_app")
    end
  end

  test "disabled database trigger closes the documentary workflow" do
    context do
      audit_case = create_case
      admin = AdminConnection.connection
      admin.execute("ALTER TABLE public.billing_historical_audit_events DISABLE TRIGGER bha_events_immutable")
      assert_raises(BillingHistoricalAuditGuard::Unavailable) do
        record(audit_case, "blocked", { "version" => 1, "blocker_codes" => [ "no_evidence" ] })
      end
      assert_equal 0, audit_case.events.count
    ensure
      admin&.execute("ALTER TABLE public.billing_historical_audit_events ENABLE ALWAYS TRIGGER bha_events_immutable")
    end
  end

  test "database assigns server timestamps and event sequence regardless of supplied values" do
    context do
      connection = ActiveRecord::Base.connection
      invoice = extra_invoice
      case_id = connection.select_value(<<~SQL).to_i
        INSERT INTO public.billing_historical_audit_cases (shop_id, invoice_id, created_by_id, request_key, created_at)
        VALUES (#{@shop.id}, #{invoice.id}, #{@seller.id}, #{connection.quote(SecureRandom.uuid)}, '2000-01-01')
        RETURNING id
      SQL
      event_id = connection.select_value(<<~SQL).to_i
        INSERT INTO public.billing_historical_audit_events
          (shop_id, audit_case_id, actor_id, event_type, event_no, payload, request_key, created_at)
        VALUES (#{@shop.id}, #{case_id}, #{@seller.id}, 'blocked', 999, '{"version":1,"blocker_codes":["no_evidence"]}',
          #{connection.quote(SecureRandom.uuid)}, '2000-01-01')
        RETURNING id
      SQL
      audit_case = BillingHistoricalAuditCase.find(case_id)
      event = BillingHistoricalAuditEvent.find(event_id)
      assert_operator audit_case.created_at, :>, 1.minute.ago
      assert_operator event.created_at, :>, 1.minute.ago
      assert_equal 1, event.event_no
    end
  end

  test "an unavailable encryption key refuses an approval without writing" do
    context do
      audit_case = create_case
      order = record(audit_case, "evidence_recorded", evidence_payload("SYNTHETIC_ORDER"))
      delivery = record(audit_case, "evidence_recorded", evidence_payload("SYNTHETIC_DELIVERY"))
      decision = record(audit_case, "evidence_recorded", evidence_payload("SYNTHETIC_DECISION"))
      provider = Object.new
      def provider.encryption_key
        raise ActiveRecord::Encryption::Errors::Configuration, "Synthetic key unavailable"
      end
      ActiveRecord::Encryption.with_encryption_context(key_provider: provider) do
        assert_raises(ActiveRecord::Encryption::Errors::Configuration) do
          approve(audit_case, [ order, delivery, decision ], expected: decision.event_no)
        end
      end
      assert_equal 3, audit_case.events.count
      assert_equal :blocked, status(audit_case)
    end
  end

  test "a waiting approval rejects a blocker committed by a separate connection" do
    context do
      audit_case = create_case
      order = record(audit_case, "evidence_recorded", evidence_payload("SYNTHETIC_ORDER"))
      delivery = record(audit_case, "evidence_recorded", evidence_payload("SYNTHETIC_DELIVERY"))
      decision = record(audit_case, "evidence_recorded", evidence_payload("SYNTHETIC_DECISION"))
      blocker = PG.connect(ENV.fetch("DATABASE_URL"))
      blocker.exec("BEGIN")
      blocker.exec(sql_event_statement(audit_case.id, "blocked", { "version" => 1, "blocker_codes" => [ "no_evidence" ] }))
      ready = Queue.new
      outcome = Queue.new
      thread = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          ActsAsTenant.with_tenant(@shop) do
            Current.set(session: @scenario.fetch(:session)) do
              ready << connection.select_value("SELECT pg_backend_pid()")
              begin
                outcome << approve(audit_case, [ order, delivery, decision ], expected: decision.event_no)
              rescue StandardError => error
                outcome << error
              end
            end
          end
        end
      end
      pid = Timeout.timeout(10) { ready.pop }
      wait_for_lock(pid, outcome)
      blocker.exec("COMMIT")
      result = Timeout.timeout(10) { outcome.pop }
      assert_kind_of BillingHistoricalAuditAnnex::Conflict, result
      assert_equal :blocked, status(audit_case)
      assert_equal [ "evidence_recorded", "evidence_recorded", "evidence_recorded", "blocked" ],
        audit_case.events.order(:event_no).pluck(:event_type)
    ensure
      blocker&.close
      thread&.join(10)
      assert_not thread&.alive?, "Approval thread did not finish"
    end
  end

  test "database serializes direct concurrent appends on distinct connections" do
    context do
      audit_case = create_case
      statement_one = sql_event_statement(audit_case.id, "blocked",
        { "version" => 1, "blocker_codes" => [ "no_evidence" ] })
      statement_two = sql_event_statement(audit_case.id, "blocked",
        { "version" => 1, "blocker_codes" => [ "date_unknown" ] })
      first = PG.connect(ENV.fetch("DATABASE_URL"))
      first.exec("BEGIN")
      first_id = first.exec(statement_one).first.fetch("id").to_i
      ready = Queue.new
      outcome = Queue.new
      thread = Thread.new do
        connection = PG.connect(ENV.fetch("DATABASE_URL"))
        ready << connection.backend_pid
        begin
          outcome << connection.exec(statement_two).first.fetch("id").to_i
        rescue StandardError => error
          outcome << error
        ensure
          connection.close
        end
      end
      pid = Timeout.timeout(10) { ready.pop }
      assert_not_equal first.backend_pid, pid
      wait_for_lock(pid, outcome, event: "advisory")
      first.exec("COMMIT")
      second_id = Timeout.timeout(10) { outcome.pop }
      assert_kind_of Integer, second_id
      assert_equal [ [ first_id, 1 ], [ second_id, 2 ] ],
        audit_case.events.order(:event_no).pluck(:id, :event_no)
    ensure
      first&.close
      thread&.join(10)
      assert_not thread&.alive?, "Append thread did not finish"
    end
  end

  test "concurrent identical requests replay one event on distinct connections" do
    context do
      audit_case = create_case
      key = SecureRandom.uuid
      ready = Queue.new
      start = Queue.new
      outcomes = Queue.new
      threads = 2.times.map do
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do |connection|
            ActsAsTenant.with_tenant(@shop) do
              Current.set(session: @scenario.fetch(:session)) do
                ready << connection.select_value("SELECT pg_backend_pid()")
                start.pop
                begin
                  outcomes << record(audit_case, "blocked",
                    { "version" => 1, "blocker_codes" => [ "no_evidence" ] }, key:)
                rescue StandardError => error
                  outcomes << error
                end
              end
            end
          end
        end
      end
      pids = 2.times.map { Timeout.timeout(10) { ready.pop } }
      assert_equal 2, pids.uniq.size
      2.times { start << true }
      results = 2.times.map { Timeout.timeout(10) { outcomes.pop } }
      results.each { |result| assert_kind_of BillingHistoricalAuditEvent, result }
      assert_equal 1, results.map(&:id).uniq.size
      assert_equal [ results.first.id ], audit_case.events.pluck(:id)
    ensure
      2.times { start << true } if start
      threads&.each { |thread| thread.join(10) }
      assert_not threads&.any?(&:alive?), "Replay threads did not finish"
    end
  end

  private
    def create_case(key: SecureRandom.uuid)
      BillingHistoricalAuditAnnex.create_case!(actor: @scenario.fetch(:seller), invoice_id: @invoice.id, request_key: key)
    end

    def status(audit_case, actor: @scenario.fetch(:seller))
      BillingHistoricalAuditAnnex.review_status!(actor:, case_id: audit_case.id)
    end

    def record(audit_case, type, payload, key: SecureRandom.uuid)
      BillingHistoricalAuditAnnex.record!(actor: @scenario.fetch(:seller), case_id: audit_case.id,
        event_type: type, payload:, request_key: key)
    end

    def evidence_payload(reference)
      kinds = { "SYNTHETIC_ORDER" => "order", "SYNTHETIC_DELIVERY" => "delivery",
        "SYNTHETIC_DECISION" => "written_decision" }
      { "version" => 1, "reference" => reference, "evidence_kind" => kinds.fetch(reference) }
    end

    def approve(audit_case, evidence, expected:, details: '{"validator_name":"SYNTHETIC_ACCOUNTANT"}',
        customer_id: @customer.id, key: SecureRandom.uuid)
      BillingHistoricalAuditAnnex.record!(actor: @scenario.fetch(:seller), case_id: audit_case.id,
        event_type: "approval_recorded", request_key: key, professional_customer_id: customer_id,
        expected_event_no: expected, protected_details: details,
        payload: { "version" => 1, "validator_role" => "accountant", "validation_date" => "2026-01-01",
          "decision_reference" => "SYNTHETIC_DECISION", "evidence_event_ids" => evidence.map { |event| event.id.to_s } })
    end

    def extra_invoice
      draft = InvoiceDraft.create!(shop: @shop, month: Date.new(2020, 1, 1), preparation_key: SecureRandom.uuid)
      version = InvoiceDraftVersion.create!(shop: @shop, invoice_draft: draft, number: 1,
        generation_key: SecureRandom.uuid, snapshot: { "synthetic" => true })
      BillingDocument.create!(shop: @shop, billing_issuer: @issuer, invoice_draft: draft,
        invoice_draft_version: version, kind: "invoice", number: @invoice.number + 1,
        request_key: SecureRandom.uuid, amount_cents: 1, snapshot: {}, fiscal_snapshot: {}, issuer_snapshot: {},
        legal_snapshot: { "version" => 2, "synthetic" => true }, issued_on: Date.new(2020, 1, 1))
    end

    def sql_case(invoice)
      connection = ActiveRecord::Base.connection
      connection.select_value(<<~SQL).to_i
        INSERT INTO public.billing_historical_audit_cases (shop_id, invoice_id, created_by_id, request_key)
        VALUES (#{@shop.id}, #{invoice.id}, #{@seller.id}, #{connection.quote(SecureRandom.uuid)}) RETURNING id
      SQL
    end

    def sql_event(case_id, type, payload, key: SecureRandom.uuid)
      ActiveRecord::Base.connection.select_value(sql_event_statement(case_id, type, payload, key:)).to_i
    end

    def sql_event_statement(case_id, type, payload, customer_id: nil, details: nil, shop_id: @shop.id, key: SecureRandom.uuid)
      connection = ActiveRecord::Base.connection
      <<~SQL
        INSERT INTO public.billing_historical_audit_events
          (shop_id, audit_case_id, actor_id, professional_customer_id, event_type, payload, protected_details, request_key)
        VALUES (#{shop_id}, #{case_id}, #{@seller.id}, #{connection.quote(customer_id)}, #{connection.quote(type)},
          #{connection.quote(payload.to_json)}::jsonb, #{connection.quote(details)}, #{connection.quote(key)})
        RETURNING id
      SQL
    end

    def sql_approval(case_id, ids)
      ActiveRecord::Base.connection.select_value(sql_event_statement(case_id, "approval_recorded",
        { "evidence_event_ids" => ids }, customer_id: @customer.id, details: "synthetic"))
    end

    def wait_for_lock(pid, outcome, event: nil)
      admin = AdminConnection.connection
      Timeout.timeout(10) do
        loop do
          unless outcome.empty?
            result = outcome.pop
            raise "Approval ended before waiting: #{result.class}: #{result.message}"
          end
          state = admin.select_one("SELECT state, wait_event_type, wait_event FROM pg_catalog.pg_stat_activity WHERE pid = #{Integer(pid)}")
          break if state && state["wait_event_type"] == "Lock" && (event.nil? || state["wait_event"] == event)

          sleep 0.02
        end
      end
    end
end
