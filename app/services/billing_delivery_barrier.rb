require "socket"

class BillingDeliveryBarrier
  class Invalid < StandardError; end

  def self.require_guards!(connection: ActiveRecord::Base.connection)
    unless Rails.env.test? && ENV["BILLING_ISOLATED_TEST"] == "1"
      raise Invalid, "Billing delivery barriers require the private isolated test runner"
    end
    require_private_namespace!
    raise Invalid, "Billing delivery barriers require PostgreSQL" unless connection.adapter_name == "PostgreSQL"

    valid = connection.uncached do
      connection.select_value(<<~SQL)
      SELECT current_database() = 'isolated_billing_test'
        AND pg_catalog.current_setting('listen_addresses') = ''
        AND pg_catalog.inet_server_addr() IS NULL
        AND public.billing_delivery_barrier_guards_valid()
        AND NOT EXISTS (
          SELECT 1 FROM pg_catalog.pg_roles r
          WHERE r.rolname IN (current_user, session_user)
            AND (r.rolsuper OR r.rolcreaterole OR r.rolreplication OR r.rolbypassrls
              OR pg_catalog.pg_has_role(r.oid, 'billing_history_writer', 'MEMBER')
              OR pg_catalog.has_table_privilege(r.oid, 'public.billing_delivery_barrier_events',
                'INSERT,UPDATE,DELETE,TRUNCATE,TRIGGER,REFERENCES')
              OR pg_catalog.has_any_column_privilege(r.oid, 'public.billing_delivery_barrier_events',
                'INSERT,UPDATE,REFERENCES')
              OR pg_catalog.has_sequence_privilege(r.oid, 'public.billing_delivery_barrier_events_id_seq', 'USAGE,UPDATE')
              OR pg_catalog.has_function_privilege(r.oid, 'public.record_billing_delivery_barrier_event()', 'EXECUTE')
              OR pg_catalog.has_schema_privilege(r.oid, 'public', 'CREATE')
              OR EXISTS (
                SELECT 1 FROM pg_catalog.pg_class c
                WHERE c.oid IN ('public.billing_email_deliveries'::regclass,
                  'public.billing_delivery_barrier_events'::regclass,
                  'public.billing_delivery_barrier_events_id_seq'::regclass)
                  AND pg_catalog.pg_has_role(r.oid, c.relowner, 'MEMBER')
              )
              OR EXISTS (
                SELECT 1 FROM pg_catalog.pg_proc p
                JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
                WHERE n.nspname = 'public' AND p.proname IN (
                  'billing_delivery_barrier_guards_valid', 'record_billing_delivery_barrier_event',
                  'guard_billing_delivery_barrier_state', 'guard_billing_delivery_barrier_event')
                  AND pg_catalog.pg_has_role(r.oid, p.proowner, 'MEMBER')
              ))
        )
      SQL
    end
    raise Invalid, "Invalid billing delivery barrier guards or connection privileges" unless valid == true

    true
  rescue ActiveRecord::ActiveRecordError => error
    raise Invalid, "Billing delivery barrier verification failed", cause: error
  end

  def self.require_private_namespace!
    valid = Process.uid == 1000 && File.realpath(Rails.root) == "/work/app" &&
      File.readlink("/proc/1/root") == "/" &&
      File.read("/work/owner").match?(/\A[0-9a-f]{24}\z/) &&
      Socket.getifaddrs.none? { |interface| (interface.flags & Socket::IFF_UP).positive? }
    raise Invalid, "Billing delivery barriers require the private isolated test namespace" unless valid
  rescue SystemCallError, IOError => error
    raise Invalid, "Billing delivery barrier namespace verification failed", cause: error
  end
  private_class_method :require_private_namespace!
end
