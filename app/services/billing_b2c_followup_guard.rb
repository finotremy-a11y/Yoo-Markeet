class BillingB2cFollowupGuard
  class Unavailable < StandardError; end

  FLAG = "BILLING_B2C_FOLLOWUP_TEST"
  TABLES = %w[billing_b2c_followups billing_b2c_followup_evaluations].freeze
  FUNCTION_BODIES = {
    "prevent_billing_record_mutation" => <<~SQL.strip,
      BEGIN
        RAISE EXCEPTION 'billing records are immutable' USING ERRCODE = '55000';
      END;
    SQL
    "set_b2c_followup_created_at" => <<~SQL.strip
      BEGIN
        NEW.created_at := clock_timestamp();
        RETURN NEW;
      END;
    SQL
  }.freeze
  private_constant :TABLES, :FUNCTION_BODIES

  def self.verify!
    unless Rails.env.test? && ENV["BILLING_ISOLATED_TEST"] == "1" && ENV[FLAG] == "1" &&
        BillingFeature.enabled?
      raise Unavailable, "B2C follow-up requires the isolated test opt-in"
    end
    BillingIsolatedSchemaGuard.verify!
    BillingDeliveryBarrier.send(:require_private_namespace!)
    connection = ActiveRecord::Base.connection
    raise Unavailable, "B2C follow-up requires PostgreSQL" unless connection.adapter_name == "PostgreSQL"

    connection.uncached do
      verify_triggers!(connection)
      verify_functions!(connection)
      verify_privileges!(connection)
    end
    true
  rescue BillingIsolatedSchemaGuard::Unavailable, BillingDeliveryBarrier::Invalid,
      ActiveRecord::ActiveRecordError => error
    raise Unavailable, "B2C follow-up guard verification failed", cause: error
  end

  def self.verify_triggers!(connection)
    rows = connection.select_rows(<<~SQL)
      SELECT c.relname, t.tgname, p.proname, t.tgtype, t.tgenabled
      FROM pg_catalog.pg_trigger t
      JOIN pg_catalog.pg_class c ON c.oid = t.tgrelid
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
      JOIN pg_catalog.pg_proc p ON p.oid = t.tgfoid
      JOIN pg_catalog.pg_namespace pn ON pn.oid = p.pronamespace
      WHERE n.nspname = 'public' AND c.relname IN ('billing_b2c_followups', 'billing_b2c_followup_evaluations')
        AND NOT t.tgisinternal AND pn.nspname = 'public' AND t.tgqual IS NULL
        AND t.tgnargs = 0 AND t.tgconstraint = 0
    SQL
    expected = TABLES.flat_map do |table|
      [
        [ table, "#{table}_timestamp", "set_b2c_followup_created_at", 7, "A" ],
        [ table, "#{table}_immutable", "prevent_billing_record_mutation", 27, "A" ],
        [ table, "#{table}_no_truncate", "prevent_billing_record_mutation", 34, "A" ]
      ]
    end
    raise Unavailable, "B2C follow-up triggers are missing or altered" unless rows.sort == expected.sort

    total = connection.select_value(<<~SQL).to_i
      SELECT count(*) FROM pg_catalog.pg_trigger t
      JOIN pg_catalog.pg_class c ON c.oid = t.tgrelid
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'public' AND c.relname IN ('billing_b2c_followups', 'billing_b2c_followup_evaluations')
        AND NOT t.tgisinternal
    SQL
    raise Unavailable, "Unexpected B2C follow-up trigger" unless total == expected.size
  end
  private_class_method :verify_triggers!

  def self.verify_functions!(connection)
    rows = connection.select_all(<<~SQL).to_a
      SELECT p.proname, p.prosrc, p.prosecdef, p.proconfig IS NULL AS default_path,
        p.proconfig = ARRAY['search_path=pg_catalog, pg_temp']::text[] AS fixed_path,
        p.pronargs, p.prorettype = 'pg_catalog.trigger'::regtype AS returns_trigger,
        l.lanname
      FROM pg_catalog.pg_proc p
      JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
      JOIN pg_catalog.pg_language l ON l.oid = p.prolang
      WHERE n.nspname = 'public' AND p.proname IN ('prevent_billing_record_mutation', 'set_b2c_followup_created_at')
    SQL
    valid = rows.size == FUNCTION_BODIES.size && rows.all? do |row|
      name = row["proname"]
      row["prosrc"].strip == FUNCTION_BODIES[name] && row["prosecdef"] == false &&
        row["pronargs"].to_i.zero? && row["returns_trigger"] == true && row["lanname"] == "plpgsql" &&
        (name == "set_b2c_followup_created_at" ? row["fixed_path"] == true : row["default_path"] == true)
    end
    raise Unavailable, "B2C follow-up functions are missing or altered" unless valid
  end
  private_class_method :verify_functions!

  def self.verify_privileges!(connection)
    valid = connection.select_value(<<~SQL)
      SELECT NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r
        WHERE r.rolname IN (current_user, session_user)
          AND (r.rolsuper OR r.rolcreaterole OR r.rolreplication OR r.rolbypassrls
            OR pg_catalog.has_schema_privilege(r.oid, 'public', 'CREATE')
            OR EXISTS (
              SELECT 1 FROM pg_catalog.pg_class c JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
              WHERE n.nspname = 'public'
                AND c.relname IN ('billing_b2c_followups', 'billing_b2c_followup_evaluations',
                  'billing_b2c_followups_id_seq', 'billing_b2c_followup_evaluations_id_seq')
                AND pg_catalog.pg_has_role(r.oid, c.relowner, 'MEMBER')
            )
            OR EXISTS (
              SELECT 1 FROM pg_catalog.pg_proc p JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
              WHERE n.nspname = 'public'
                AND p.proname IN ('prevent_billing_record_mutation', 'set_b2c_followup_created_at')
                AND pg_catalog.pg_has_role(r.oid, p.proowner, 'MEMBER')
            )
            OR EXISTS (
              SELECT 1 FROM (VALUES ('billing_b2c_followups'), ('billing_b2c_followup_evaluations')) AS t(name)
              WHERE pg_catalog.has_table_privilege(r.oid, 'public.' || t.name, 'UPDATE,DELETE,TRUNCATE,TRIGGER')
                OR pg_catalog.has_any_column_privilege(r.oid, 'public.' || t.name, 'UPDATE')
                OR pg_catalog.has_sequence_privilege(r.oid, 'public.' || t.name || '_id_seq', 'UPDATE')
            ))
      )
      AND (
        SELECT bool_and(pg_catalog.has_table_privilege(current_user, 'public.' || t.name, 'SELECT')
          AND pg_catalog.has_table_privilege(current_user, 'public.' || t.name, 'INSERT')
          AND pg_catalog.has_sequence_privilege(current_user, 'public.' || t.name || '_id_seq', 'USAGE'))
        FROM (VALUES ('billing_b2c_followups'), ('billing_b2c_followup_evaluations')) AS t(name)
      )
    SQL
    raise Unavailable, "B2C follow-up connection privileges are unsafe" unless valid == true
  end
  private_class_method :verify_privileges!
end
