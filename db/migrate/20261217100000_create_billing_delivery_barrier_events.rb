class CreateBillingDeliveryBarrierEvents < ActiveRecord::Migration[8.1]
  def up
    isolated_database = Rails.env.test? && ENV["BILLING_ISOLATED_TEST"] == "1" && select_value(<<~SQL)
      SELECT current_database() = 'isolated_billing_test'
        AND pg_catalog.current_setting('listen_addresses') = ''
        AND pg_catalog.inet_server_addr() IS NULL
    SQL
    unless isolated_database == true
      raise "Billing delivery barriers may only be migrated by the isolated test runner"
    end

    create_table :billing_delivery_barrier_events do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :billing_email_delivery_id, null: false
      t.string :event_type, null: false
      t.datetime :created_at, null: false
    end
    add_index :billing_delivery_barrier_events, [ :shop_id, :billing_email_delivery_id, :event_type ],
      unique: true, name: "index_billing_delivery_barrier_events_identity"
    add_foreign_key :billing_delivery_barrier_events, :billing_email_deliveries,
      column: [ :billing_email_delivery_id, :shop_id ], primary_key: [ :id, :shop_id ],
      name: "fk_billing_delivery_barrier_event_delivery"
    add_check_constraint :billing_delivery_barrier_events,
      "event_type IN ('created', 'blocked_before_attempt')", name: "billing_delivery_barrier_event_type"

    execute <<~SQL
      CREATE FUNCTION public.billing_delivery_barrier_guards_valid() RETURNS boolean
      LANGUAGE plpgsql STABLE SET search_path = pg_catalog, pg_temp AS $function$
      BEGIN
        RETURN (
        SELECT
          EXISTS (
            SELECT 1 FROM pg_catalog.pg_roles
            WHERE rolname = 'billing_history_writer' AND NOT rolcanlogin AND NOT rolsuper
              AND NOT rolcreatedb AND NOT rolcreaterole AND NOT rolinherit
              AND NOT rolreplication AND NOT rolbypassrls
          )
          AND NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_auth_members m
            JOIN pg_catalog.pg_roles r ON r.oid = m.member
            WHERE m.roleid = 'billing_history_writer'::regrole AND NOT r.rolsuper
          )
          AND NOT EXISTS (
            SELECT 1 FROM (VALUES
              ('billing_email_deliveries', 'billing_email_delivery_barrier_events', 'record_billing_delivery_barrier_event', 21),
              ('billing_email_deliveries', 'billing_email_delivery_barrier_state', 'guard_billing_delivery_barrier_state', 19),
              ('billing_delivery_barrier_events', 'billing_delivery_barrier_events_guard', 'guard_billing_delivery_barrier_event', 31),
              ('billing_delivery_barrier_events', 'billing_delivery_barrier_events_no_truncate', 'guard_billing_delivery_barrier_event', 34)
            ) AS expected(table_name, trigger_name, function_name, trigger_type)
            WHERE NOT EXISTS (
              SELECT 1 FROM pg_catalog.pg_trigger t
              JOIN pg_catalog.pg_class c ON c.oid = t.tgrelid
              JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
              JOIN pg_catalog.pg_proc p ON p.oid = t.tgfoid
              WHERE n.nspname = 'public' AND c.relname = expected.table_name
                AND t.tgname = expected.trigger_name AND t.tgtype = expected.trigger_type
                AND t.tgenabled = 'A' AND NOT t.tgisinternal AND t.tgqual IS NULL
                AND t.tgconstraint = 0 AND NOT t.tgdeferrable AND NOT t.tginitdeferred
                AND t.tgnargs = 0 AND t.tgattr = ''::int2vector
                AND p.pronamespace = n.oid AND p.proname = expected.function_name
                AND p.pronargs = 0 AND p.prorettype = 'trigger'::regtype
                AND CASE WHEN p.proname = 'record_billing_delivery_barrier_event'
                  THEN p.prosecdef AND p.proowner = 'billing_history_writer'::regrole
                    AND p.proconfig = ARRAY['search_path=pg_catalog, pg_temp']
                  ELSE NOT p.prosecdef AND p.proowner = c.relowner
                    AND p.proconfig = ARRAY['search_path=pg_catalog, pg_temp'] END
            )
          )
          AND pg_catalog.has_table_privilege('billing_history_writer', 'public.billing_delivery_barrier_events', 'INSERT')
          AND pg_catalog.has_table_privilege('billing_history_writer', 'public.billing_delivery_barrier_events', 'SELECT')
          AND pg_catalog.has_sequence_privilege('billing_history_writer', 'public.billing_delivery_barrier_events_id_seq', 'USAGE')
          AND NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_class
            WHERE oid IN ('public.billing_delivery_barrier_events'::regclass,
                'public.billing_delivery_barrier_events_id_seq'::regclass)
              AND relowner = 'billing_history_writer'::regrole
          )
          AND NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_class c,
              LATERAL pg_catalog.aclexplode(COALESCE(c.relacl, pg_catalog.acldefault(
                CASE WHEN c.relkind = 'S' THEN 's'::"char" ELSE 'r'::"char" END, c.relowner))) a
            LEFT JOIN pg_catalog.pg_roles r ON r.oid = a.grantee
            WHERE c.oid IN ('public.billing_delivery_barrier_events'::regclass,
                'public.billing_delivery_barrier_events_id_seq'::regclass)
              AND a.grantee <> c.relowner AND NOT COALESCE(r.rolsuper, false)
              AND (a.grantee <> 'billing_history_writer'::regrole
                AND a.privilege_type <> 'SELECT'
                OR a.grantee = 'billing_history_writer'::regrole AND
                  (a.is_grantable OR a.privilege_type NOT IN ('SELECT', 'INSERT', 'USAGE')))
          )
          AND NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_attribute att,
              LATERAL pg_catalog.aclexplode(att.attacl) a
            LEFT JOIN pg_catalog.pg_roles r ON r.oid = a.grantee
            WHERE att.attrelid = 'public.billing_delivery_barrier_events'::regclass
              AND a.privilege_type <> 'SELECT'
              AND a.grantee <> (SELECT relowner FROM pg_catalog.pg_class WHERE oid = att.attrelid)
              AND NOT COALESCE(r.rolsuper, false)
          )
          AND NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_proc p,
              LATERAL pg_catalog.aclexplode(COALESCE(p.proacl, pg_catalog.acldefault('f', p.proowner))) a
            LEFT JOIN pg_catalog.pg_roles r ON r.oid = a.grantee
            WHERE p.oid = 'public.record_billing_delivery_barrier_event()'::regprocedure
              AND a.grantee <> p.proowner AND NOT COALESCE(r.rolsuper, false)
          )
        );
      END;
      $function$;

      CREATE FUNCTION public.guard_billing_delivery_barrier_state() RETURNS trigger
      LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $function$
      BEGIN
        IF NOT public.billing_delivery_barrier_guards_valid() THEN
          RAISE EXCEPTION 'Invalid billing delivery barrier guards or privileges' USING ERRCODE = '42501';
        END IF;
        IF (OLD.id, OLD.shop_id) IS DISTINCT FROM (NEW.id, NEW.shop_id) THEN
          RAISE EXCEPTION 'Billing delivery identity is immutable' USING ERRCODE = '23514';
        END IF;
        IF OLD.attempted_at IS NOT NULL AND OLD.attempted_at IS DISTINCT FROM NEW.attempted_at THEN
          RAISE EXCEPTION 'Billing delivery attempt timestamp is immutable' USING ERRCODE = '23514';
        END IF;
        IF OLD.status = 'blocked' AND OLD.last_error_code = 'eligibility:review_required' AND
            (NEW.status, NEW.last_error_code, NEW.attempted_at) IS DISTINCT FROM
            (OLD.status, OLD.last_error_code, OLD.attempted_at) THEN
          RAISE EXCEPTION 'Billing delivery pre-attempt barrier is terminal' USING ERRCODE = '23514';
        END IF;
        RETURN NEW;
      END;
      $function$;

      CREATE FUNCTION public.record_billing_delivery_barrier_event() RETURNS trigger
      LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $function$
      DECLARE watched boolean;
      BEGIN
        IF NOT public.billing_delivery_barrier_guards_valid() THEN
          RAISE EXCEPTION 'Invalid billing delivery barrier guards or privileges' USING ERRCODE = '42501';
        END IF;
        IF TG_OP = 'UPDATE' THEN
          SELECT EXISTS (
            SELECT 1 FROM public.billing_delivery_barrier_events
            WHERE shop_id = OLD.shop_id AND billing_email_delivery_id = OLD.id AND event_type = 'created'
          ) INTO watched;
          IF watched THEN
            IF (OLD.shop_id, OLD.billing_document_id, OLD.billing_document_file_id,
                OLD.professional_customer_id, OLD.professional_contact_id, OLD.actor_id, OLD.request_key,
                OLD.correlation_id, OLD.recipient_digest, OLD.shop_context_version,
                OLD.recipient_confirmed_at) IS DISTINCT FROM
              (NEW.shop_id, NEW.billing_document_id, NEW.billing_document_file_id,
                NEW.professional_customer_id, NEW.professional_contact_id, NEW.actor_id, NEW.request_key,
                NEW.correlation_id, NEW.recipient_digest, NEW.shop_context_version,
                NEW.recipient_confirmed_at)
              OR OLD.request_session_id IS DISTINCT FROM NEW.request_session_id AND NEW.request_session_id IS NOT NULL THEN
              RAISE EXCEPTION 'Billing delivery barrier identity is immutable' USING ERRCODE = '23514';
            END IF;
            IF NEW.status IN ('simulating', 'simulated_accepted', 'simulated_unknown', 'simulated_failed')
                AND NEW.attempted_at IS NULL THEN
              RAISE EXCEPTION 'Billing delivery attempted states require an attempt timestamp' USING ERRCODE = '23514';
            END IF;
            IF OLD.status <> 'pending' AND NEW.status = 'pending' THEN
              RAISE EXCEPTION 'Billing delivery cannot return to pending after leaving it' USING ERRCODE = '23514';
            END IF;
          END IF;
        END IF;
        IF TG_OP = 'INSERT' THEN
          IF NEW.status = 'pending' AND NEW.attempted_at IS NULL THEN
            INSERT INTO public.billing_delivery_barrier_events
              (shop_id, billing_email_delivery_id, event_type, created_at)
            VALUES (NEW.shop_id, NEW.id, 'created', clock_timestamp());
          END IF;
        ELSIF OLD.status = 'pending' AND OLD.attempted_at IS NULL
            AND NEW.status = 'blocked' AND NEW.last_error_code = 'eligibility:review_required'
            AND NEW.attempted_at IS NULL AND EXISTS (
              SELECT 1 FROM public.billing_delivery_barrier_events
              WHERE shop_id = NEW.shop_id AND billing_email_delivery_id = NEW.id AND event_type = 'created'
            ) THEN
          INSERT INTO public.billing_delivery_barrier_events
            (shop_id, billing_email_delivery_id, event_type, created_at)
          VALUES (NEW.shop_id, NEW.id, 'blocked_before_attempt', clock_timestamp());
        END IF;
        RETURN NEW;
      END;
      $function$;

      CREATE FUNCTION public.guard_billing_delivery_barrier_event() RETURNS trigger
      LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $function$
      BEGIN
        IF TG_OP <> 'INSERT' THEN
          RAISE EXCEPTION 'Billing delivery barrier events are append-only' USING ERRCODE = '55000';
        END IF;
        IF current_user <> 'billing_history_writer' OR pg_catalog.pg_trigger_depth() <> 2
            OR NOT public.billing_delivery_barrier_guards_valid() THEN
          RAISE EXCEPTION 'Billing delivery barrier events must be generated by the delivery trigger'
            USING ERRCODE = '42501';
        END IF;
        RETURN NEW;
      END;
      $function$;

      CREATE TRIGGER billing_email_delivery_barrier_state BEFORE UPDATE ON public.billing_email_deliveries
        FOR EACH ROW EXECUTE FUNCTION public.guard_billing_delivery_barrier_state();
      CREATE TRIGGER billing_email_delivery_barrier_events AFTER INSERT OR UPDATE ON public.billing_email_deliveries
        FOR EACH ROW EXECUTE FUNCTION public.record_billing_delivery_barrier_event();
      CREATE TRIGGER billing_delivery_barrier_events_guard BEFORE INSERT OR UPDATE OR DELETE
        ON public.billing_delivery_barrier_events
        FOR EACH ROW EXECUTE FUNCTION public.guard_billing_delivery_barrier_event();
      CREATE TRIGGER billing_delivery_barrier_events_no_truncate BEFORE TRUNCATE
        ON public.billing_delivery_barrier_events
        FOR EACH STATEMENT EXECUTE FUNCTION public.guard_billing_delivery_barrier_event();
      ALTER TABLE public.billing_email_deliveries ENABLE ALWAYS TRIGGER billing_email_delivery_barrier_state;
      ALTER TABLE public.billing_email_deliveries ENABLE ALWAYS TRIGGER billing_email_delivery_barrier_events;
      ALTER TABLE public.billing_delivery_barrier_events ENABLE ALWAYS TRIGGER billing_delivery_barrier_events_guard;
      ALTER TABLE public.billing_delivery_barrier_events ENABLE ALWAYS TRIGGER billing_delivery_barrier_events_no_truncate;
    SQL
    execute BillingSchemaDumper::DELIVERY_BARRIER_PRIVILEGES_SQL
    execute <<~SQL
      DO $$ BEGIN
        IF NOT public.billing_delivery_barrier_guards_valid() THEN
          RAISE EXCEPTION 'Invalid billing delivery barrier guards or privileges';
        END IF;
      END $$;
    SQL
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end
