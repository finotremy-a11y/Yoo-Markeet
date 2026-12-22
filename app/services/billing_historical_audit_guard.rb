require "digest"
require Rails.root.join("lib/billing_isolated_schema_guard")

class BillingHistoricalAuditGuard
  class Unavailable < StandardError; end

  FLAG = "BILLING_HISTORICAL_AUDIT_TEST"
  TABLES = %w[billing_historical_audit_cases billing_historical_audit_events].freeze
  FUNCTION_DIGESTS = {
    "billing_historical_audit_lock_key" => "16c467a2f9defc38b91dfac4271b78eebaccb553ab943f23d969e17b44673053",
    "billing_historical_audit_case_insert" => "7ca4e11630002acd67b3ef80f23957c4c25baeccb3036e82c93d865e6a3ee3aa",
    "billing_historical_audit_event_insert" => "8375db6a14a7296fa0e00482d2856c8533b413a08a4cc119d95f81bb1b157f6a",
    "billing_historical_audit_immutable" => "ee908e5b2b91b6bbf1b65d30c24e662608f757349a8e905e49ca1c7c8dc42231"
  }.freeze
  private_constant :TABLES, :FUNCTION_DIGESTS

  def self.verify!
    unless Rails.env.test? && ENV["BILLING_ISOLATED_TEST"] == "1" && ENV[FLAG] == "1" &&
        BillingFeature.enabled?
      raise Unavailable, "Historical audit requires the isolated test opt-in"
    end
    BillingIsolatedSchemaGuard.verify!
    BillingDeliveryBarrier.send(:require_private_namespace!)
    connection = ActiveRecord::Base.connection
    raise Unavailable, "Historical audit requires PostgreSQL" unless connection.adapter_name == "PostgreSQL"

    connection.uncached do
      verify_triggers!(connection)
      verify_functions!(connection)
      verify_constraints!(connection)
      verify_privileges!(connection)
    end
    true
  rescue BillingIsolatedSchemaGuard::Unavailable, BillingDeliveryBarrier::Invalid,
      ActiveRecord::ActiveRecordError => error
    raise Unavailable, "Historical audit guard verification failed", cause: error
  end

  def self.verify_triggers!(connection)
    actual = connection.select_rows(<<~SQL)
      SELECT c.relname, t.tgname, p.proname, t.tgtype, t.tgenabled
      FROM pg_catalog.pg_trigger t
      JOIN pg_catalog.pg_class c ON c.oid = t.tgrelid
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
      JOIN pg_catalog.pg_proc p ON p.oid = t.tgfoid
      JOIN pg_catalog.pg_namespace pn ON pn.oid = p.pronamespace
      WHERE n.nspname = 'public' AND c.relname IN ('billing_historical_audit_cases', 'billing_historical_audit_events')
        AND NOT t.tgisinternal AND pn.nspname = 'public' AND t.tgqual IS NULL
        AND t.tgnargs = 0 AND t.tgconstraint = 0
    SQL
    expected = TABLES.zip(%w[cases events], %w[case event]).flat_map do |table, suffix, singular|
      [
        [ table, "bha_#{suffix}_insert", "billing_historical_audit_#{singular}_insert", 7, "A" ],
        [ table, "bha_#{suffix}_immutable", "billing_historical_audit_immutable", 27, "A" ],
        [ table, "bha_#{suffix}_no_truncate", "billing_historical_audit_immutable", 34, "A" ]
      ]
    end
    raise Unavailable, "Historical audit triggers are missing or altered" unless actual.sort == expected.sort

    count = connection.select_value(<<~SQL).to_i
      SELECT count(*) FROM pg_catalog.pg_trigger t
      JOIN pg_catalog.pg_class c ON c.oid = t.tgrelid
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'public' AND c.relname IN ('billing_historical_audit_cases', 'billing_historical_audit_events')
        AND NOT t.tgisinternal
    SQL
    raise Unavailable, "Unexpected historical audit trigger" unless count == expected.size
  end
  private_class_method :verify_triggers!

  def self.verify_functions!(connection)
    rows = connection.select_all(<<~SQL).to_a
      SELECT p.proname, p.prosrc, p.prosecdef, p.pronargs, p.provolatile, l.lanname,
        p.proconfig = ARRAY['search_path=pg_catalog, pg_temp']::text[] AS fixed_path,
        pg_catalog.format_type(p.prorettype, NULL) AS result_type
      FROM pg_catalog.pg_proc p
      JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
      JOIN pg_catalog.pg_language l ON l.oid = p.prolang
      WHERE n.nspname = 'public' AND p.proname IN
        ('billing_historical_audit_lock_key', 'billing_historical_audit_case_insert',
         'billing_historical_audit_event_insert', 'billing_historical_audit_immutable')
    SQL
    valid = rows.size == FUNCTION_DIGESTS.size && rows.all? do |row|
      name = row["proname"]
      lock_function = name == "billing_historical_audit_lock_key"
      FUNCTION_DIGESTS[name] == Digest::SHA256.hexdigest(row.fetch("prosrc").strip) &&
        row["prosecdef"] == false && row["fixed_path"] == true &&
        row["pronargs"].to_i == (lock_function ? 1 : 0) &&
        row["result_type"] == (lock_function ? "bigint" : "trigger") &&
        row["lanname"] == (lock_function ? "sql" : "plpgsql") &&
        row["provolatile"] == (lock_function ? "i" : "v")
    end
    raise Unavailable, "Historical audit functions are missing or altered" unless valid
  end
  private_class_method :verify_functions!

  def self.verify_constraints!(connection)
    valid = connection.select_value(<<~SQL)
      SELECT
        (SELECT count(*) = 11 AND bool_and(convalidated)
         FROM pg_catalog.pg_constraint
         WHERE connamespace = 'public'::regnamespace AND conname IN
          ('bha_case_invoice_kind', 'bha_case_created_at', 'bha_case_invoice_fk', 'bha_event_case_fk',
           'bha_event_customer_fk', 'bha_event_type', 'bha_event_number', 'bha_event_created_at',
           'bha_event_payload', 'bha_event_details', 'bha_event_approval'))
        AND (SELECT count(*) = 5 AND bool_and(i.indisunique AND i.indisvalid)
         FROM pg_catalog.pg_index i JOIN pg_catalog.pg_class c ON c.oid = i.indexrelid
         JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
         WHERE n.nspname = 'public' AND c.relname IN
          ('bha_case_shop_invoice', 'bha_case_shop_request', 'bha_case_identity',
           'bha_event_shop_request', 'bha_event_order'))
    SQL
    raise Unavailable, "Historical audit constraints are missing or altered" unless valid == true
  end
  private_class_method :verify_constraints!

  def self.verify_privileges!(connection)
    valid = connection.select_value(<<~SQL)
      SELECT NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r
        WHERE r.rolname IN (current_user, session_user)
          AND (r.rolsuper OR r.rolcreaterole OR r.rolreplication OR r.rolbypassrls
            OR pg_catalog.has_schema_privilege(r.oid, 'public', 'CREATE')
            OR EXISTS (
              SELECT 1 FROM pg_catalog.pg_class c JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
              WHERE n.nspname = 'public' AND c.relname IN
                ('billing_historical_audit_cases', 'billing_historical_audit_events',
                 'billing_historical_audit_cases_id_seq', 'billing_historical_audit_events_id_seq')
                AND pg_catalog.pg_has_role(r.oid, c.relowner, 'MEMBER')
            )
            OR EXISTS (
              SELECT 1 FROM pg_catalog.pg_proc p JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
              WHERE n.nspname = 'public' AND p.proname LIKE 'billing_historical_audit_%'
                AND pg_catalog.pg_has_role(r.oid, p.proowner, 'MEMBER')
            )
            OR EXISTS (
              SELECT 1 FROM (VALUES ('billing_historical_audit_cases'), ('billing_historical_audit_events')) AS t(name)
              WHERE pg_catalog.has_table_privilege(r.oid, 'public.' || t.name, 'UPDATE,DELETE,TRUNCATE,TRIGGER')
                OR pg_catalog.has_any_column_privilege(r.oid, 'public.' || t.name, 'UPDATE')
                OR pg_catalog.has_sequence_privilege(r.oid, 'public.' || t.name || '_id_seq', 'UPDATE')
            ))
      )
      AND (
        SELECT bool_and(pg_catalog.has_table_privilege(current_user, 'public.' || t.name, 'SELECT')
          AND pg_catalog.has_table_privilege(current_user, 'public.' || t.name, 'INSERT')
          AND pg_catalog.has_sequence_privilege(current_user, 'public.' || t.name || '_id_seq', 'USAGE'))
        FROM (VALUES ('billing_historical_audit_cases'), ('billing_historical_audit_events')) AS t(name)
      )
    SQL
    raise Unavailable, "Historical audit connection privileges are unsafe" unless valid == true
  end
  private_class_method :verify_privileges!
end
