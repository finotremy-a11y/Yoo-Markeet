require_relative "../../lib/billing_isolated_schema_guard"

class CreateBillingB2cHandoverEvents < ActiveRecord::Migration[8.1]
  def up
    BillingIsolatedSchemaGuard.verify!

    create_table :billing_b2c_handover_events do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :order_id, null: false
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.uuid :request_key, null: false
      t.string :action, null: false
      t.bigint :original_event_id
      t.jsonb :items, null: false
      t.datetime :occurred_at, null: false, default: -> { "clock_timestamp()" }
    end
    add_index :billing_b2c_handover_events, [ :shop_id, :request_key ], unique: true,
      name: "b2c_handover_request"
    add_index :billing_b2c_handover_events, [ :order_id, :shop_id ], name: "b2c_handover_order"
    add_index :billing_b2c_handover_events, [ :id, :shop_id, :order_id ], unique: true,
      name: "b2c_handover_identity"
    add_index :billing_b2c_handover_events, :original_event_id, unique: true,
      where: "original_event_id IS NOT NULL", name: "b2c_handover_one_successor"
    add_index :billing_b2c_handover_events, [ :shop_id, :order_id ], unique: true,
      where: "action = 'record'", name: "b2c_handover_one_root"
    add_foreign_key :billing_b2c_handover_events, :orders,
      column: [ :order_id, :shop_id ], primary_key: [ :id, :shop_id ], name: "b2c_handover_order_fk"
    add_foreign_key :billing_b2c_handover_events, :billing_b2c_handover_events,
      column: [ :original_event_id, :shop_id, :order_id ], primary_key: [ :id, :shop_id, :order_id ],
      name: "b2c_handover_predecessor_fk"
    add_check_constraint :billing_b2c_handover_events,
      "(action = 'record' AND original_event_id IS NULL) OR " \
        "(action IN ('correct', 'invalidate') AND original_event_id IS NOT NULL)",
      name: "b2c_handover_action"
    add_check_constraint :billing_b2c_handover_events, "original_event_id IS NULL OR original_event_id <> id",
      name: "b2c_handover_not_self"
    add_check_constraint :billing_b2c_handover_events,
      "(action = 'invalidate' AND items = '[]'::jsonb) OR " \
        "(action IN ('record', 'correct') AND jsonb_typeof(items) = 'array' AND jsonb_array_length(items) > 0)",
      name: "b2c_handover_items"
    add_check_constraint :billing_b2c_handover_events, "isfinite(occurred_at)", name: "b2c_handover_time"

    execute <<~SQL
      CREATE FUNCTION public.guard_b2c_handover_event() RETURNS trigger
      LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $function$
      DECLARE
        sale record;
        item jsonb;
        item_count integer;
      BEGIN
        IF current_database() <> 'isolated_billing_test'
            OR current_setting('listen_addresses') <> '' OR inet_server_addr() IS NOT NULL THEN
          RAISE EXCEPTION 'B2C handover requires an isolated test database' USING ERRCODE = '42501';
        END IF;
        IF TG_OP <> 'INSERT' THEN
          RAISE EXCEPTION 'B2C handover events are append-only' USING ERRCODE = '55000';
        END IF;
        SELECT id, shop_id, status, anonymized_at, professional_customer_id INTO sale
          FROM public.orders WHERE id = NEW.order_id AND shop_id = NEW.shop_id FOR UPDATE;
        IF NOT FOUND OR sale.anonymized_at IS NOT NULL OR sale.professional_customer_id IS NOT NULL THEN
          RAISE EXCEPTION 'Invalid handover order' USING ERRCODE = '23514';
        END IF;
        IF EXISTS (SELECT 1 FROM public.billing_b2c_handover_events
            WHERE shop_id = NEW.shop_id AND order_id = NEW.order_id AND action = 'invalidate') THEN
          RAISE EXCEPTION 'Withdrawal is terminal; re-attestation is not supported' USING ERRCODE = '23514';
        END IF;
        IF NEW.action = 'invalidate' THEN
          IF NEW.items IS DISTINCT FROM '[]'::jsonb
              OR NOT EXISTS (SELECT 1 FROM public.billing_b2c_handover_events
                WHERE id = NEW.original_event_id AND shop_id = NEW.shop_id AND order_id = NEW.order_id
                  AND action IN ('record', 'correct'))
              OR EXISTS (SELECT 1 FROM public.billing_b2c_handover_events
                WHERE original_event_id = NEW.original_event_id) THEN
            RAISE EXCEPTION 'Withdrawal must reference the active attestation with no items' USING ERRCODE = '23514';
          END IF;
          NEW.occurred_at := clock_timestamp();
          RETURN NEW;
        END IF;
        PERFORM id FROM public.order_items WHERE order_id = NEW.order_id AND shop_id = NEW.shop_id
          ORDER BY id FOR UPDATE;
        SELECT count(*) INTO item_count FROM public.order_items
          WHERE order_id = NEW.order_id AND shop_id = NEW.shop_id;
        IF jsonb_typeof(NEW.items) IS DISTINCT FROM 'array' THEN
          RAISE EXCEPTION 'Malformed handover snapshot' USING ERRCODE = '23514';
        END IF;
        IF item_count = 0 OR jsonb_array_length(NEW.items) <> item_count THEN
          RAISE EXCEPTION 'A complete handover snapshot is required' USING ERRCODE = '23514';
        END IF;
        FOR item IN SELECT value FROM jsonb_array_elements(NEW.items) LOOP
          IF jsonb_typeof(item) IS DISTINCT FROM 'object' THEN
            RAISE EXCEPTION 'Malformed handover item' USING ERRCODE = '23514';
          END IF;
          IF NOT item ?& ARRAY['order_item_id', 'quantity']
              OR item - ARRAY['order_item_id', 'quantity'] <> '{}'::jsonb
              OR jsonb_typeof(item->'order_item_id') IS DISTINCT FROM 'number'
              OR (item->>'order_item_id') !~ '^[1-9][0-9]{0,18}$'
              OR jsonb_typeof(item->'quantity') IS DISTINCT FROM 'string'
              OR (item->>'quantity') !~ '^[0-9]{1,9}(\\.[0-9]{1,3})?$' THEN
            RAISE EXCEPTION 'Malformed handover item' USING ERRCODE = '23514';
          END IF;
          IF NOT EXISTS (
            SELECT 1 FROM public.order_items
            WHERE id = (item->>'order_item_id')::bigint AND shop_id = NEW.shop_id
              AND order_id = NEW.order_id AND quantity = (item->>'quantity')::numeric
              AND quantity > 0
          ) THEN
            RAISE EXCEPTION 'Partial, excessive or foreign handover item' USING ERRCODE = '23514';
          END IF;
        END LOOP;
        IF (SELECT count(DISTINCT value->>'order_item_id') FROM jsonb_array_elements(NEW.items)) <> item_count THEN
          RAISE EXCEPTION 'Duplicate handover item' USING ERRCODE = '23514';
        END IF;
        IF NEW.action = 'record' THEN
          IF NEW.original_event_id IS NOT NULL OR sale.status NOT IN ('ready', 'in_delivery')
              OR EXISTS (SELECT 1 FROM public.billing_b2c_handover_events
                WHERE shop_id = NEW.shop_id AND order_id = NEW.order_id) THEN
            RAISE EXCEPTION 'Handover root already exists or order is not ready' USING ERRCODE = '23514';
          END IF;
        ELSIF NEW.action = 'correct' THEN
          IF sale.status NOT IN ('ready', 'in_delivery', 'delivered')
              OR NOT EXISTS (SELECT 1 FROM public.billing_b2c_handover_events
                WHERE id = NEW.original_event_id AND shop_id = NEW.shop_id AND order_id = NEW.order_id
                  AND action IN ('record', 'correct'))
              OR EXISTS (SELECT 1 FROM public.billing_b2c_handover_events
                WHERE original_event_id = NEW.original_event_id) THEN
            RAISE EXCEPTION 'Correction must extend the current tip' USING ERRCODE = '23514';
          END IF;
        ELSE
          RAISE EXCEPTION 'Unknown handover action' USING ERRCODE = '23514';
        END IF;
        NEW.occurred_at := clock_timestamp();
        RETURN NEW;
      END;
      $function$;
      CREATE TRIGGER b2c_handover_append BEFORE INSERT OR UPDATE OR DELETE
        ON public.billing_b2c_handover_events
        FOR EACH ROW EXECUTE FUNCTION public.guard_b2c_handover_event();
      CREATE TRIGGER b2c_handover_no_truncate BEFORE TRUNCATE
        ON public.billing_b2c_handover_events
        FOR EACH STATEMENT EXECUTE FUNCTION public.guard_b2c_handover_event();
      ALTER TABLE public.billing_b2c_handover_events ENABLE ALWAYS TRIGGER b2c_handover_append;
      ALTER TABLE public.billing_b2c_handover_events ENABLE ALWAYS TRIGGER b2c_handover_no_truncate;
    SQL
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end
