require_relative "../../lib/billing_isolated_schema_guard"

class EnableB2cPartialHandovers < ActiveRecord::Migration[8.1]
  def up
    BillingIsolatedSchemaGuard.verify!

    remove_check_constraint :billing_b2c_handover_events, name: "b2c_handover_action"
    add_check_constraint :billing_b2c_handover_events,
      "(action = 'record' AND original_event_id IS NULL) OR " \
        "(action IN ('correct', 'invalidate', 'amend') AND original_event_id IS NOT NULL)",
      name: "b2c_handover_action"
    remove_check_constraint :billing_b2c_handover_events, name: "b2c_handover_items"
    add_check_constraint :billing_b2c_handover_events,
      "(action = 'invalidate' AND items = '[]'::jsonb) OR " \
        "(action IN ('record', 'correct', 'amend') AND jsonb_typeof(items) = 'array' AND jsonb_array_length(items) > 0)",
      name: "b2c_handover_items"
    remove_check_constraint :billing_b2c_handover_events, name: "b2c_handover_reason"
    add_check_constraint :billing_b2c_handover_events,
      "(action <> 'amend' AND reason IS NULL) OR " \
        "(action = 'amend' AND reason IS NOT NULL AND " \
        "reason IN ('attestation_error', 'goods_returned', 'goods_not_delivered'))",
      name: "b2c_handover_reason"

    execute <<~SQL
      CREATE OR REPLACE FUNCTION public.guard_b2c_handover_event() RETURNS trigger
      LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $function$
      DECLARE
        sale record;
        predecessor record;
        item jsonb;
        item_count bigint;
        snapshot_count integer;
        invoice_count bigint;
        invoice_event_id bigint;
        invoice_shop_id bigint;
        invoice_fiscal jsonb;
        frozen_quantity numeric;
        matching_lines bigint;
        chain_count bigint;
        order_event_count bigint;
        chain_invalid boolean;
        invoice_in_chain boolean;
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

        SELECT count(*), min(b2c_handover_event_id), min(shop_id)
          INTO invoice_count, invoice_event_id, invoice_shop_id
          FROM public.billing_documents WHERE kind = 'invoice' AND b2c_order_id = NEW.order_id;
        IF invoice_count > 1 OR (invoice_count = 1 AND
            (invoice_shop_id IS DISTINCT FROM NEW.shop_id OR invoice_event_id IS NULL)) THEN
          RAISE EXCEPTION 'Ambiguous B2C invoice' USING ERRCODE = '23514';
        END IF;
        IF invoice_count = 1 AND NEW.action = 'amend' AND
            NEW.reason IN ('goods_returned', 'goods_not_delivered') THEN
          SELECT fiscal_snapshot INTO invoice_fiscal FROM public.billing_documents
            WHERE kind = 'invoice' AND b2c_order_id = NEW.order_id
              AND shop_id = NEW.shop_id AND b2c_handover_event_id = invoice_event_id;
          IF NOT FOUND OR jsonb_typeof(invoice_fiscal) IS DISTINCT FROM 'object'
              OR jsonb_typeof(invoice_fiscal->'source_order_id') IS DISTINCT FROM 'number'
              OR (invoice_fiscal->>'source_order_id') !~ '^[1-9][0-9]{0,18}$'
              OR (invoice_fiscal->>'source_order_id')::numeric <> NEW.order_id
              OR jsonb_typeof(invoice_fiscal->'shop_id') IS DISTINCT FROM 'number'
              OR (invoice_fiscal->>'shop_id') !~ '^[1-9][0-9]{0,18}$'
              OR (invoice_fiscal->>'shop_id')::numeric <> NEW.shop_id
              OR invoice_fiscal->>'currency' IS DISTINCT FROM 'EUR'
              OR jsonb_typeof(invoice_fiscal->'lines') IS DISTINCT FROM 'array'
              OR jsonb_array_length(invoice_fiscal->'lines') = 0 THEN
            RAISE EXCEPTION 'Invalid B2C invoice fiscal snapshot' USING ERRCODE = '23514';
          END IF;
        END IF;

        SELECT count(*) INTO order_event_count FROM public.billing_b2c_handover_events
          WHERE order_id = NEW.order_id;
        IF NEW.action = 'record' THEN
          IF NEW.original_event_id IS NOT NULL OR sale.status NOT IN ('ready', 'in_delivery')
              OR order_event_count <> 0 OR invoice_count <> 0 THEN
            RAISE EXCEPTION 'Handover root already exists or order is not ready' USING ERRCODE = '23514';
          END IF;
        ELSE
          SELECT id, action, reason INTO predecessor FROM public.billing_b2c_handover_events
            WHERE id = NEW.original_event_id AND shop_id = NEW.shop_id AND order_id = NEW.order_id;
          IF NOT FOUND OR EXISTS (SELECT 1 FROM public.billing_b2c_handover_events
              WHERE original_event_id = NEW.original_event_id) THEN
            RAISE EXCEPTION 'Handover must extend the current tip' USING ERRCODE = '23514';
          END IF;

          WITH RECURSIVE ancestors AS (
            SELECT e.id, e.shop_id, e.order_id, e.action, e.reason, e.original_event_id,
              ARRAY[e.id] AS path, false AS cycle
            FROM public.billing_b2c_handover_events e WHERE e.id = NEW.original_event_id
            UNION ALL
            SELECT e.id, e.shop_id, e.order_id, e.action, e.reason, e.original_event_id,
              a.path || e.id, e.id = ANY(a.path)
            FROM ancestors a JOIN public.billing_b2c_handover_events e ON e.id = a.original_event_id
            WHERE NOT a.cycle
          )
          SELECT count(*),
            COALESCE(bool_or(
              a.cycle OR a.shop_id IS DISTINCT FROM NEW.shop_id OR a.order_id IS DISTINCT FROM NEW.order_id
              OR (a.original_event_id IS NULL AND (a.action <> 'record' OR a.reason IS NOT NULL))
              OR (a.original_event_id IS NOT NULL AND (
                p.id IS NULL OR (
                  (a.action IN ('correct', 'invalidate') AND a.reason IS NULL AND
                    (p.action IN ('record', 'correct') OR
                      (p.action = 'amend' AND p.reason = 'attestation_error')))
                  OR (a.action = 'amend' AND a.reason = 'attestation_error' AND p.action = 'invalidate')
                  OR (a.action = 'amend' AND a.reason IN ('goods_returned', 'goods_not_delivered') AND
                    (p.action = 'invalidate' OR
                      (p.action = 'amend' AND p.reason IN ('goods_returned', 'goods_not_delivered'))))
                ) IS NOT TRUE
              ))
            ), true)
              OR count(*) FILTER (WHERE a.original_event_id IS NULL AND a.action = 'record') <> 1,
            COALESCE(bool_or(a.id = invoice_event_id AND
              (a.action IN ('record', 'correct') OR
                (a.action = 'amend' AND a.reason = 'attestation_error'))), false)
          INTO chain_count, chain_invalid, invoice_in_chain
          FROM ancestors a LEFT JOIN public.billing_b2c_handover_events p ON p.id = a.original_event_id;

          IF chain_invalid OR chain_count <> order_event_count OR
              (invoice_count = 1 AND NOT invoice_in_chain) THEN
            RAISE EXCEPTION 'Inconsistent handover chain or disconnected invoice' USING ERRCODE = '23514';
          END IF;

          IF NEW.action IN ('correct', 'invalidate') THEN
            IF (predecessor.action IN ('record', 'correct') OR
                (predecessor.action = 'amend' AND predecessor.reason = 'attestation_error')) IS NOT TRUE THEN
              RAISE EXCEPTION 'Operation requires an active attestation' USING ERRCODE = '23514';
            END IF;
            IF NEW.action = 'correct' AND invoice_count <> 0 THEN
              RAISE EXCEPTION 'An invoiced attestation cannot be corrected' USING ERRCODE = '23514';
            END IF;
          ELSIF NEW.action = 'amend' THEN
            IF NEW.reason = 'attestation_error' THEN
              IF predecessor.action <> 'invalidate' OR invoice_count <> 0 THEN
                RAISE EXCEPTION 'Invalid unbilled handover correction' USING ERRCODE = '23514';
              END IF;
            ELSIF NEW.reason IN ('goods_returned', 'goods_not_delivered') THEN
              IF invoice_count <> 1 OR NOT invoice_in_chain OR
                  (predecessor.action <> 'invalidate' AND
                    NOT (predecessor.action = 'amend' AND
                      predecessor.reason IN ('goods_returned', 'goods_not_delivered'))) THEN
                RAISE EXCEPTION 'Invalid post-invoice handover amendment' USING ERRCODE = '23514';
              END IF;
            ELSE
              RAISE EXCEPTION 'Invalid handover amendment reason' USING ERRCODE = '23514';
            END IF;
          ELSE
            RAISE EXCEPTION 'Unknown handover action' USING ERRCODE = '23514';
          END IF;
        END IF;

        IF NEW.action <> 'amend' AND NEW.reason IS NOT NULL THEN
          RAISE EXCEPTION 'Reason is reserved for amendments' USING ERRCODE = '23514';
        END IF;
        IF NEW.action = 'invalidate' THEN
          IF NEW.items IS DISTINCT FROM '[]'::jsonb THEN
            RAISE EXCEPTION 'Withdrawal cannot declare items' USING ERRCODE = '23514';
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
        snapshot_count := jsonb_array_length(NEW.items);
        IF item_count = 0 OR snapshot_count = 0 OR snapshot_count > item_count THEN
          RAISE EXCEPTION 'Invalid handover snapshot size' USING ERRCODE = '23514';
        END IF;
        IF invoice_count = 1 AND NEW.action = 'amend' AND
            NEW.reason IN ('goods_returned', 'goods_not_delivered') THEN
          IF (SELECT count(*) FROM jsonb_array_elements(invoice_fiscal->'lines')) <>
              (SELECT count(*) FROM jsonb_array_elements(invoice_fiscal->'lines') AS invoice_line(value)
                WHERE jsonb_typeof(invoice_line.value) = 'object'
                  AND jsonb_typeof(invoice_line.value->'source_item_id') = 'number'
                  AND (invoice_line.value->>'source_item_id') ~ '^[1-9][0-9]{0,18}$'
                  AND jsonb_typeof(invoice_line.value->'quantity') = 'string'
                  AND (invoice_line.value->>'quantity') ~ '^[0-9]{1,9}(\\.[0-9]{1,3})?$'
                  AND (invoice_line.value->>'quantity')::numeric > 0)
              OR (SELECT count(DISTINCT invoice_line.value->>'source_item_id')
                FROM jsonb_array_elements(invoice_fiscal->'lines') AS invoice_line(value)) <>
                  jsonb_array_length(invoice_fiscal->'lines') THEN
            RAISE EXCEPTION 'Malformed B2C invoice lines' USING ERRCODE = '23514';
          END IF;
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
              AND order_id = NEW.order_id AND (item->>'quantity')::numeric > 0
              AND (item->>'quantity')::numeric <= quantity AND quantity > 0
          ) THEN
            RAISE EXCEPTION 'Excessive or foreign handover item' USING ERRCODE = '23514';
          END IF;
          IF invoice_count = 1 AND NEW.action = 'amend' AND
              NEW.reason IN ('goods_returned', 'goods_not_delivered') THEN
            SELECT count(*), min((invoice_line.value->>'quantity')::numeric)
              INTO matching_lines, frozen_quantity
              FROM jsonb_array_elements(invoice_fiscal->'lines') AS invoice_line(value)
              WHERE invoice_line.value->>'source_item_id' = item->>'order_item_id';
            IF matching_lines <> 1 OR (item->>'quantity')::numeric > frozen_quantity THEN
              RAISE EXCEPTION 'Handover quantity exceeds or is absent from the invoice' USING ERRCODE = '23514';
            END IF;
          END IF;
        END LOOP;
        IF (SELECT count(DISTINCT value->>'order_item_id') FROM jsonb_array_elements(NEW.items)) <> snapshot_count THEN
          RAISE EXCEPTION 'Duplicate handover item' USING ERRCODE = '23514';
        END IF;
        IF NEW.action IN ('record', 'correct') OR
            (NEW.action = 'amend' AND NEW.reason = 'attestation_error') THEN
          IF sale.status NOT IN ('ready', 'in_delivery', 'delivered') THEN
            RAISE EXCEPTION 'Order is not eligible for correction' USING ERRCODE = '23514';
          END IF;
        END IF;
        NEW.occurred_at := clock_timestamp();
        RETURN NEW;
      END;
      $function$;
      ALTER TABLE public.billing_b2c_handover_events ENABLE ALWAYS TRIGGER b2c_handover_append;
      ALTER TABLE public.billing_b2c_handover_events ENABLE ALWAYS TRIGGER b2c_handover_no_truncate;
    SQL
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end
