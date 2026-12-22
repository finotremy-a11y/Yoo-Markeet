require "active_record/schema_dumper"
require "active_record/tasks/database_tasks"

module BillingSchemaDumper
  B2C_TEST_TABLES = %w[billing_b2c_handover_events billing_b2c_order_confirmations
    billing_b2c_followups billing_b2c_followup_evaluations].freeze
  B2C_TEST_VERSIONS = %w[20261217110000 20261217120000 20261217130000 20261217140000 20261217150000 20261217160000 20261217170000].freeze

  def self.refuse_b2c_test_schema!(connection)
    migrations = connection.pool.schema_migration
    if B2C_TEST_TABLES.any? { |table| connection.data_source_exists?(table) } ||
        (migrations.table_exists? && (migrations.versions & B2C_TEST_VERSIONS).any?)
      raise "B2C isolated test schema cannot be dumped; preserve the general schema"
    end
  end

  EXPECTED = {
    "billing_document_files" => [ "billing_document_files_immutable", "prevent_billing_record_mutation", 27 ],
    "billing_delivery_observations" => [ "billing_delivery_observations_immutable", "prevent_billing_record_mutation", 27 ],
    "billing_delivery_reconciliations" => [ "billing_delivery_reconciliations_immutable", "prevent_billing_record_mutation", 27 ],
    "billing_execution_authorizations" => [ "billing_execution_authorizations_immutable", "prevent_billing_record_mutation", 27 ],
    "billing_execution_evidences" => [ "billing_execution_evidences_immutable", "prevent_billing_record_mutation", 27 ],
    "billing_execution_eligibility_evidences" => [ "billing_execution_eligibility_evidences_immutable", "prevent_billing_record_mutation", 27 ],
    "billing_local_simulations" => [ "billing_local_simulations_immutable", "prevent_billing_record_mutation", 27 ],
    "billing_eligibility_decisions" => [ "billing_eligibility_decisions_immutable", "prevent_billing_record_mutation", 27 ],
    "billing_eligibility_reviews" => [ "billing_eligibility_reviews_immutable", "prevent_billing_record_mutation", 27 ],
    "billing_documents" => [ "billing_documents_immutable", "prevent_billing_record_mutation", 27 ],
    "billing_document_deliveries" => [ "billing_document_deliveries_immutable", "prevent_billing_record_mutation", 27 ],
    "billing_invoice_lines" => [ "billing_invoice_lines_immutable", "prevent_billing_record_mutation", 27 ],
    "billing_credit_lines" => [ "billing_credit_lines_immutable", "prevent_billing_record_mutation", 27 ],
    "billing_invoice_fees" => [ "billing_invoice_fees_immutable", "prevent_billing_record_mutation", 27 ],
    "billing_credit_fees" => [ "billing_credit_fees_immutable", "prevent_billing_record_mutation", 27 ],
    "billing_issuers" => [ "billing_issuer_identity_immutable", "prevent_billing_issuer_identity_change", 19 ],
    "billing_accounting_periods" => [ "billing_accounting_period_history", "billing_accounting_period_history", 21 ],
    "delivery_note_buyer_attributions" => [ "delivery_note_buyer_attribution_guard", "guard_delivery_note_buyer_attribution", 23 ]
  }.freeze
  FEE_TABLES = %w[billing_invoice_fees billing_credit_fees].freeze
  FEE_MIGRATION_VERSION = "20261211143000"
  RETENTION_TABLES = %w[billing_accounting_periods delivery_note_buyer_attributions].freeze
  RETENTION_MIGRATION_VERSION = "20261211150000"
  ELIGIBILITY_REVIEW_MIGRATION_VERSION = "20261215150000"
  ELIGIBILITY_DECISION_MIGRATION_VERSION = "20261215160000"
  DELIVERY_RECONCILIATION_TABLES = %w[billing_delivery_observations billing_delivery_reconciliations].freeze
  DELIVERY_RECONCILIATION_MIGRATION_VERSION = "20261215170000"
  EXECUTION_AUTHORIZATION_TABLES = %w[billing_execution_authorizations billing_execution_evidences].freeze
  EXECUTION_AUTHORIZATION_MIGRATION_VERSION = "20261215180000"
  EXECUTION_ELIGIBILITY_MIGRATION_VERSION = "20261215190000"
  LOCAL_SIMULATION_MIGRATION_VERSION = "20261215200000"
  ISOLATED_SCHEMA_HEADER = [
    'require Rails.root.join("lib/billing_isolated_schema_guard")',
    "BillingIsolatedSchemaGuard.verify!"
  ].freeze
  EMAIL_CONSENT_MIGRATION_VERSION = "20261216130000"
  EMAIL_CONSENT_GUARDS = {
    "billing_email_consent_events_immutable" => [ "billing_email_consent_events", "prevent_billing_record_mutation", 27 ],
    "billing_email_channel_evaluations_immutable" => [ "billing_email_channel_evaluations", "prevent_billing_record_mutation", 27 ],
    "billing_email_channel_evaluation_identity" => [ "billing_email_channel_evaluations", "validate_billing_email_channel_evaluation_identity", 7 ]
  }.freeze
  EMAIL_CONSENT_FUNCTION_BODIES = {
    "prevent_billing_record_mutation" => <<~SQL.strip,
      BEGIN
        RAISE EXCEPTION 'billing records are immutable' USING ERRCODE = '55000';
      END;
    SQL
    "validate_billing_email_channel_evaluation_identity" => <<~SQL.strip
      DECLARE delivery_row record;
      BEGIN
        SELECT shop_id, billing_document_id, professional_customer_id, professional_contact_id, recipient_digest
          INTO delivery_row FROM public.billing_email_deliveries WHERE id = NEW.billing_email_delivery_id;
        IF NOT FOUND OR delivery_row.shop_id <> NEW.shop_id OR
            delivery_row.billing_document_id <> NEW.billing_document_id OR
            delivery_row.professional_customer_id <> NEW.professional_customer_id OR
            delivery_row.professional_contact_id <> NEW.professional_contact_id OR
            delivery_row.recipient_digest <> NEW.recipient_digest THEN
          RAISE EXCEPTION 'billing email channel evaluation identity mismatch' USING ERRCODE = '23503';
        END IF;
        RETURN NEW;
      END;
    SQL
  }.freeze
  DELIVERY_BARRIER_MIGRATION_VERSION = "20261217100000"
  DELIVERY_BARRIER_FUNCTIONS = %w[
    billing_delivery_barrier_guards_valid guard_billing_delivery_barrier_state
    record_billing_delivery_barrier_event guard_billing_delivery_barrier_event
  ].freeze
  DELIVERY_BARRIER_PRIVILEGES_SQL = <<~SQL.freeze
    DO $$
    DECLARE grantee_name text;
    BEGIN
      IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles
        WHERE rolname = 'billing_history_writer' AND NOT rolcanlogin AND NOT rolsuper
          AND NOT rolcreatedb AND NOT rolcreaterole AND NOT rolinherit
          AND NOT rolreplication AND NOT rolbypassrls
      ) THEN
        RAISE EXCEPTION 'A restricted billing_history_writer role must be provisioned first';
      END IF;
      REVOKE ALL ON public.billing_delivery_barrier_events FROM PUBLIC;
      REVOKE ALL ON SEQUENCE public.billing_delivery_barrier_events_id_seq FROM PUBLIC;
      REVOKE ALL ON FUNCTION public.record_billing_delivery_barrier_event() FROM PUBLIC;
      FOR grantee_name IN SELECT rolname FROM pg_catalog.pg_roles
        WHERE oid <> (SELECT relowner FROM pg_catalog.pg_class
          WHERE oid = 'public.billing_delivery_barrier_events'::regclass) AND NOT rolsuper
      LOOP
        EXECUTE format('REVOKE ALL ON public.billing_delivery_barrier_events FROM %I', grantee_name);
        EXECUTE format('REVOKE ALL ON SEQUENCE public.billing_delivery_barrier_events_id_seq FROM %I', grantee_name);
        EXECUTE format('REVOKE ALL ON FUNCTION public.record_billing_delivery_barrier_event() FROM %I', grantee_name);
      END LOOP;
      GRANT USAGE ON SCHEMA public TO billing_history_writer;
      GRANT SELECT, INSERT ON public.billing_delivery_barrier_events TO billing_history_writer;
      GRANT USAGE ON SEQUENCE public.billing_delivery_barrier_events_id_seq TO billing_history_writer;
      ALTER FUNCTION public.record_billing_delivery_barrier_event() OWNER TO billing_history_writer;
    END $$;
  SQL

  private
    def header(stream)
      BillingSchemaDumper.refuse_b2c_test_schema!(@connection)
      migrations = @connection.pool.schema_migration
      if @connection.adapter_name == "PostgreSQL" &&
          (@connection.data_source_exists?("billing_delivery_barrier_events") ||
            (migrations.table_exists? && migrations.versions.include?(DELIVERY_BARRIER_MIGRATION_VERSION)))
        stream.puts(*ISOLATED_SCHEMA_HEADER)
        stream.puts
      end
      super
    end

    def trailer(stream)
      if @connection.adapter_name == "PostgreSQL"
        dump_billing_guards(stream)
        dump_billing_email_consent_guards(stream)
        dump_billing_delivery_barrier_guards(stream)
      end
      super
    end

    def dump_billing_email_consent_guards(stream)
      tables = %w[billing_email_consent_events billing_email_channel_evaluations]
      present = tables.select { |table| @connection.data_source_exists?(table) }
      migrations = @connection.pool.schema_migration
      migrated = migrations.table_exists? && migrations.versions.include?(EMAIL_CONSENT_MIGRATION_VERSION)
      return if present.empty? && !migrated

      raise "Incomplete billing email consent schema; refusing schema dump" unless present.size == tables.size

      guards = @connection.select_all(<<~SQL).to_a
        SELECT c.relname AS table_name, t.tgname AS trigger_name, t.tgtype AS trigger_type,
          t.tgenabled AS enabled, p.proname AS function_name, p.prosrc AS function_body,
          pg_catalog.pg_get_functiondef(p.oid) AS function_definition,
          pg_catalog.pg_get_triggerdef(t.oid) AS trigger_definition,
          t.tgqual IS NULL AND t.tgconstraint = 0 AND NOT t.tgdeferrable AND NOT t.tginitdeferred
            AND t.tgnargs = 0 AND t.tgattr = ''::int2vector AS plain_trigger,
          p.pronargs = 0 AND p.prorettype = 'trigger'::regtype AND NOT p.prosecdef
            AND p.proconfig IS NULL AND p.proowner = c.relowner AND l.lanname = 'plpgsql' AS plain_function
        FROM pg_catalog.pg_trigger t
        JOIN pg_catalog.pg_class c ON c.oid = t.tgrelid
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        JOIN pg_catalog.pg_proc p ON p.oid = t.tgfoid AND p.pronamespace = n.oid
        JOIN pg_catalog.pg_language l ON l.oid = p.prolang
        WHERE n.nspname = 'public' AND NOT t.tgisinternal
          AND t.tgname IN (#{EMAIL_CONSENT_GUARDS.keys.map { |name| @connection.quote(name) }.join(", ")})
      SQL
      selected = EMAIL_CONSENT_GUARDS.map do |name, (table, function, type)|
        guard = guards.find { |row| row["trigger_name"] == name && row["table_name"] == table }
        unless guard && guard["function_name"] == function && guard["trigger_type"].to_i == type &&
            %w[O A].include?(guard["enabled"]) && guard["plain_trigger"] && guard["plain_function"] &&
            guard["function_body"].strip == EMAIL_CONSENT_FUNCTION_BODIES.fetch(function)
          raise "Missing or invalid billing email database guard #{table}.#{name}; refusing schema dump"
        end
        guard
      end

      identity = selected.find { |guard| guard["function_name"] == "validate_billing_email_channel_evaluation_identity" }
      stream.puts "  execute #{identity.fetch('function_definition').dump}"
      selected.each do |guard|
        stream.puts "  execute #{guard.fetch('trigger_definition').dump}"
        next unless guard["enabled"] == "A"

        table = @connection.quote_table_name(guard.fetch("table_name"))
        trigger = @connection.quote_column_name(guard.fetch("trigger_name"))
        stream.puts "  execute #{("ALTER TABLE #{table} ENABLE ALWAYS TRIGGER #{trigger}").dump}"
      end
    end

    def dump_billing_delivery_barrier_guards(stream)
      migrations = @connection.pool.schema_migration
      present = @connection.data_source_exists?("billing_delivery_barrier_events")
      migrated = migrations.table_exists? && migrations.versions.include?(DELIVERY_BARRIER_MIGRATION_VERSION)
      return unless present || migrated

      unless present && @connection.select_value("SELECT public.billing_delivery_barrier_guards_valid()")
        raise "Invalid billing delivery barrier guards or privileges; refusing schema dump"
      end

      definitions = @connection.select_values(<<~SQL)
        SELECT pg_catalog.pg_get_functiondef(p.oid)
        FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public' AND p.pronargs = 0
          AND p.proname IN (#{DELIVERY_BARRIER_FUNCTIONS.map { |name| @connection.quote(name) }.join(", ")})
        ORDER BY p.proname
      SQL
      raise "Incomplete billing delivery barrier functions; refusing schema dump" unless definitions.size == 4

      definitions.each { |definition| stream.puts "  execute #{definition.dump}" }
      triggers = @connection.select_values(<<~SQL)
        SELECT pg_catalog.pg_get_triggerdef(t.oid)
        FROM pg_catalog.pg_trigger t
        WHERE t.tgrelid IN ('public.billing_email_deliveries'::regclass,
          'public.billing_delivery_barrier_events'::regclass)
          AND t.tgname IN ('billing_email_delivery_barrier_state', 'billing_email_delivery_barrier_events',
            'billing_delivery_barrier_events_guard', 'billing_delivery_barrier_events_no_truncate')
        ORDER BY t.tgname
      SQL
      triggers.each { |definition| stream.puts "  execute #{definition.dump}" }
      {
        "billing_email_deliveries" => %w[billing_email_delivery_barrier_state billing_email_delivery_barrier_events],
        "billing_delivery_barrier_events" => %w[billing_delivery_barrier_events_guard billing_delivery_barrier_events_no_truncate]
      }.each do |table, names|
        names.each { |name| stream.puts "  execute #{("ALTER TABLE public.#{table} ENABLE ALWAYS TRIGGER #{name}").dump}" }
      end
      stream.puts "  execute #{DELIVERY_BARRIER_PRIVILEGES_SQL.dump}"
      stream.puts '  execute "DO $$ BEGIN IF NOT public.billing_delivery_barrier_guards_valid() THEN RAISE EXCEPTION \'Invalid billing delivery barrier guards or privileges\'; END IF; END $$;"'
    end

    def dump_billing_guards(stream)
      present = EXPECTED.keys.select { |name| @connection.data_source_exists?(name) }
      return if present.empty?
      expected = EXPECTED
      migrations = @connection.pool.schema_migration
      unless @connection.data_source_exists?("billing_document_files") ||
          (migrations.table_exists? && migrations.versions.include?("20261214123000"))
        expected = expected.except("billing_document_files")
      end
      unless @connection.data_source_exists?("billing_eligibility_reviews") ||
          (migrations.table_exists? && migrations.versions.include?(ELIGIBILITY_REVIEW_MIGRATION_VERSION))
        expected = expected.except("billing_eligibility_reviews")
      end
      unless @connection.data_source_exists?("billing_eligibility_decisions") ||
          (migrations.table_exists? && migrations.versions.include?(ELIGIBILITY_DECISION_MIGRATION_VERSION))
        expected = expected.except("billing_eligibility_decisions")
      end
      if (present & DELIVERY_RECONCILIATION_TABLES).empty? &&
          !(migrations.table_exists? && migrations.versions.include?(DELIVERY_RECONCILIATION_MIGRATION_VERSION))
        expected = expected.except(*DELIVERY_RECONCILIATION_TABLES)
      end
      if (present & EXECUTION_AUTHORIZATION_TABLES).empty? &&
          !(migrations.table_exists? && migrations.versions.include?(EXECUTION_AUTHORIZATION_MIGRATION_VERSION))
        expected = expected.except(*EXECUTION_AUTHORIZATION_TABLES)
      end
      unless @connection.data_source_exists?("billing_execution_eligibility_evidences") ||
          (migrations.table_exists? && migrations.versions.include?(EXECUTION_ELIGIBILITY_MIGRATION_VERSION))
        expected = expected.except("billing_execution_eligibility_evidences")
      end
      unless @connection.data_source_exists?("billing_local_simulations") ||
          (migrations.table_exists? && migrations.versions.include?(LOCAL_SIMULATION_MIGRATION_VERSION))
        expected = expected.except("billing_local_simulations")
      end
      if (present & RETENTION_TABLES).empty? &&
          !(migrations.table_exists? && migrations.versions.include?(RETENTION_MIGRATION_VERSION))
        expected = expected.except(*RETENTION_TABLES)
      end
      if (present & FEE_TABLES).empty? &&
          !(migrations.table_exists? && migrations.versions.include?(FEE_MIGRATION_VERSION))
        expected = expected.except(*FEE_TABLES)
      end
      raise "Incomplete billing schema; refusing schema dump" unless present.size == expected.size

      guards = @connection.select_all(<<~SQL).to_a
        SELECT c.relname AS table_name, t.tgname AS trigger_name, t.tgenabled AS enabled,
          t.tgtype AS trigger_type, p.proname AS function_name,
          t.tgqual IS NULL AS unconditional, t.tgnargs AS trigger_arguments, p.pronargs AS function_arguments,
          p.prosecdef AS security_definer, pg_catalog.pg_get_userbyid(p.proowner) AS function_owner,
          pg_catalog.pg_get_functiondef(p.oid) AS function_definition,
          pg_catalog.pg_get_triggerdef(t.oid) AS trigger_definition
        FROM pg_catalog.pg_trigger t
        JOIN pg_catalog.pg_class c ON c.oid = t.tgrelid
        JOIN pg_catalog.pg_proc p ON p.oid = t.tgfoid
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        WHERE NOT t.tgisinternal AND n.oid = p.pronamespace AND pg_catalog.pg_table_is_visible(c.oid)
          AND c.relname IN ('billing_document_files', 'billing_delivery_observations', 'billing_delivery_reconciliations',
            'billing_execution_authorizations', 'billing_execution_evidences', 'billing_execution_eligibility_evidences', 'billing_local_simulations',
            'billing_eligibility_decisions', 'billing_eligibility_reviews', 'billing_documents', 'billing_document_deliveries', 'billing_invoice_lines',
            'billing_credit_lines', 'billing_invoice_fees', 'billing_credit_fees', 'billing_issuers',
            'billing_accounting_periods', 'delivery_note_buyer_attributions')
      SQL
      selected = expected.map do |table, (trigger, function, type)|
        guard = guards.find { |row| row["table_name"] == table && row["trigger_name"] == trigger }
        unless guard && guard["function_name"] == function && guard["trigger_type"].to_i == type &&
            guard["unconditional"] && guard["trigger_arguments"].to_i.zero? && guard["function_arguments"].to_i.zero? &&
            %w[O A].include?(guard["enabled"])
          raise "Missing or invalid billing database guard #{table}.#{trigger}; refusing schema dump"
        end
        guard
      end
      if expected.key?("billing_accounting_periods")
        history = selected.find { |guard| guard["table_name"] == "billing_accounting_periods" }
        unless @connection.data_source_exists?("billing_accounting_period_events") &&
            history["security_definer"] && history["function_owner"] == "billing_history_writer"
          raise "Invalid accounting period history guard; refusing schema dump"
        end
      end

      stream.puts
      selected.map { |guard| guard.fetch("function_definition") }.uniq.each do |definition|
        stream.puts "  execute #{definition.dump}"
      end
      if expected.key?("billing_accounting_periods")
        role_check = <<~SQL
          DO $$
          BEGIN
            IF NOT EXISTS (
              SELECT 1 FROM pg_catalog.pg_roles
              WHERE rolname = 'billing_history_writer' AND NOT rolcanlogin AND NOT rolsuper
                AND NOT rolcreatedb AND NOT rolcreaterole AND NOT rolinherit
                AND NOT rolreplication AND NOT rolbypassrls
            ) THEN
              RAISE EXCEPTION 'A restricted billing_history_writer role must be provisioned first';
            END IF;
          END;
          $$;
        SQL
        stream.puts "  execute #{role_check.dump}"
        stream.puts '  execute "REVOKE INSERT, UPDATE, DELETE ON billing_accounting_period_events FROM PUBLIC"'
        stream.puts '  execute "REVOKE DELETE ON delivery_note_buyer_attributions FROM PUBLIC"'
        stream.puts '  execute "GRANT USAGE ON SCHEMA public TO billing_history_writer"'
        stream.puts '  execute "GRANT INSERT ON billing_accounting_period_events TO billing_history_writer"'
        stream.puts '  execute "GRANT USAGE, SELECT ON SEQUENCE billing_accounting_period_events_id_seq TO billing_history_writer"'
        stream.puts '  execute "ALTER FUNCTION billing_accounting_period_history() OWNER TO billing_history_writer"'
      end
      selected.each do |guard|
        stream.puts "  execute #{guard.fetch('trigger_definition').dump}"
        next unless guard["enabled"] == "A"

        table = @connection.quote_table_name(guard.fetch("table_name"))
        trigger = @connection.quote_column_name(guard.fetch("trigger_name"))
        stream.puts "  execute #{("ALTER TABLE #{table} ENABLE ALWAYS TRIGGER #{trigger}").dump}"
      end
    end
end

ActiveRecord::SchemaDumper.prepend(BillingSchemaDumper)

module BillingDatabaseTasksDumpGuard
  def dump_schema(db_config, format = db_config.schema_format)
    if db_config.schema_dump && schema_dump_path(db_config, format)
      with_temporary_pool(db_config) do |pool|
        pool.with_connection { |connection| BillingSchemaDumper.refuse_b2c_test_schema!(connection) }
      end
    end
    super
  end
end

ActiveRecord::Tasks::DatabaseTasks.singleton_class.prepend(BillingDatabaseTasksDumpGuard)

schema = ENV["SCHEMA"]
test_schema = Rails.root.join("db/billing_test_schema.rb")
if schema.present? && File.file?(schema)
  guarded_dump = File.open(schema) do |file|
    BillingSchemaDumper::ISOLATED_SCHEMA_HEADER.all? { |line| file.gets&.chomp == line }
  end
end
if schema.present? && File.file?(schema) && (File.identical?(schema, test_schema) || guarded_dump)
  require Rails.root.join("lib/billing_isolated_schema_guard")
  BillingIsolatedSchemaGuard.verify!
end
