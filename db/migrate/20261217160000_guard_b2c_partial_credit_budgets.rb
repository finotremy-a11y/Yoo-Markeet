require_relative "../../lib/billing_isolated_schema_guard"

class GuardB2cPartialCreditBudgets < ActiveRecord::Migration[8.1]
  def up
    BillingIsolatedSchemaGuard.verify!
    if select_value(<<~SQL)
        SELECT EXISTS (
          SELECT 1 FROM public.billing_documents credit
          JOIN public.billing_documents invoice ON invoice.id = credit.original_invoice_id
          WHERE credit.kind = 'credit' AND invoice.b2c_order_id IS NOT NULL
        )
      SQL
      raise "Existing B2C credits require explicit reconciliation before installing this test guard"
    end

    execute <<~SQL
      CREATE FUNCTION public.guard_b2c_credit_budgets() RETURNS trigger
      LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $function$
      DECLARE
        invoice record;
        evidence record;
        line jsonb;
        source jsonb;
        fee jsonb;
        rate jsonb;
        source_rate jsonb;
        quantity numeric;
        used_quantity numeric;
        used_base numeric;
        used_commercial numeric;
        used_tax numeric;
        used_total numeric;
        current_base numeric;
        current_tax numeric;
        current_total numeric;
        current_commercial numeric;
        match_count bigint;
        distinct_count bigint;
        basis_count bigint;
        basis text;
        linked boolean;
        cyclic boolean;
        rate_value numeric;
      BEGIN
        IF NEW.kind <> 'credit' THEN
          RETURN NEW;
        END IF;
        SELECT id, shop_id, b2c_order_id, b2c_handover_event_id, amount_cents, fiscal_snapshot
          INTO invoice FROM public.billing_documents
          WHERE id = NEW.original_invoice_id AND kind = 'invoice';
        IF NOT FOUND OR invoice.b2c_order_id IS NULL THEN
          RETURN NEW;
        END IF;
        IF current_database() <> 'isolated_billing_test'
            OR current_setting('listen_addresses') <> '' OR inet_server_addr() IS NOT NULL
            OR current_setting('transaction_isolation') <> 'read committed' THEN
          RAISE EXCEPTION 'B2C credit budgets require an isolated read committed transaction' USING ERRCODE = '42501';
        END IF;
        SELECT id, shop_id, b2c_order_id, b2c_handover_event_id, amount_cents, fiscal_snapshot
          INTO invoice FROM public.billing_documents WHERE id = NEW.original_invoice_id FOR UPDATE;
        IF invoice.shop_id IS DISTINCT FROM NEW.shop_id OR invoice.b2c_handover_event_id IS NULL THEN
          RAISE EXCEPTION 'B2C invoice identity mismatch' USING ERRCODE = '23514';
        END IF;
        IF jsonb_typeof(invoice.fiscal_snapshot->'lines') IS DISTINCT FROM 'array'
            OR jsonb_typeof(invoice.fiscal_snapshot->'fees') IS DISTINCT FROM 'array'
            OR jsonb_typeof(invoice.fiscal_snapshot->'totals'->'rates') IS DISTINCT FROM 'array'
            OR jsonb_typeof(NEW.fiscal_snapshot->'lines') IS DISTINCT FROM 'array'
            OR jsonb_typeof(NEW.fiscal_snapshot->'fees') IS DISTINCT FROM 'array'
            OR jsonb_typeof(NEW.fiscal_snapshot->'totals'->'rates') IS DISTINCT FROM 'array' THEN
          RAISE EXCEPTION 'Malformed B2C fiscal evidence' USING ERRCODE = '23514';
        END IF;
        IF NEW.snapshot->>'format' = 'b2c_test_total_credit_v1' THEN
          IF NEW.fiscal_snapshot IS DISTINCT FROM invoice.fiscal_snapshot OR NEW.amount_cents <> invoice.amount_cents THEN
            RAISE EXCEPTION 'Total B2C credit must match the invoice' USING ERRCODE = '23514';
          END IF;
        ELSIF NEW.snapshot->>'format' = 'b2c_test_partial_credit_v1' THEN
          IF jsonb_typeof(NEW.snapshot->'handover_trace_id') IS DISTINCT FROM 'number'
              OR (NEW.snapshot->>'handover_trace_id') !~ '^[1-9][0-9]{0,18}$' THEN
            RAISE EXCEPTION 'Invalid B2C correction identity' USING ERRCODE = '23514';
          END IF;
          SELECT id, reason, items INTO evidence FROM public.billing_b2c_handover_events
            WHERE id = (NEW.snapshot->>'handover_trace_id')::bigint
              AND shop_id = invoice.shop_id AND order_id = invoice.b2c_order_id
              AND action = 'amend' AND reason IN ('goods_returned', 'goods_not_delivered');
          IF NOT FOUND OR evidence.reason IS DISTINCT FROM NEW.snapshot->>'reason'
              OR jsonb_typeof(evidence.items) IS DISTINCT FROM 'array' THEN
            RAISE EXCEPTION 'Missing B2C correction evidence' USING ERRCODE = '23514';
          END IF;
          WITH RECURSIVE chain AS (
            SELECT e.id, e.original_event_id, ARRAY[e.id] AS path, false AS cycle
              FROM public.billing_b2c_handover_events e WHERE e.id = evidence.id
            UNION ALL
            SELECT e.id, e.original_event_id, c.path || e.id, e.id = ANY(c.path)
              FROM chain c JOIN public.billing_b2c_handover_events e ON e.id = c.original_event_id
              WHERE NOT c.cycle AND e.shop_id = invoice.shop_id AND e.order_id = invoice.b2c_order_id
          )
          SELECT COALESCE(bool_or(id = invoice.b2c_handover_event_id), false), COALESCE(bool_or(cycle), true)
            INTO linked, cyclic FROM chain;
          IF NOT linked OR cyclic THEN
            RAISE EXCEPTION 'B2C correction does not link to invoice' USING ERRCODE = '23514';
          END IF;
        ELSE
          RAISE EXCEPTION 'Unsupported B2C credit format' USING ERRCODE = '23514';
        END IF;

        SELECT COALESCE(sum(d.amount_cents), 0) INTO used_total FROM public.billing_documents d
          WHERE d.original_invoice_id = invoice.id AND d.kind = 'credit';
        IF used_total + NEW.amount_cents > invoice.amount_cents THEN
          RAISE EXCEPTION 'B2C invoice amount budget exceeded' USING ERRCODE = '23514';
        END IF;
        IF jsonb_array_length(NEW.fiscal_snapshot->'lines') = 0 THEN
          RAISE EXCEPTION 'B2C credit requires goods' USING ERRCODE = '23514';
        END IF;
        SELECT count(*), count(DISTINCT value->>'source_item_id') INTO match_count, distinct_count
          FROM jsonb_array_elements(NEW.fiscal_snapshot->'lines');
        IF match_count <> distinct_count THEN
          RAISE EXCEPTION 'Duplicate B2C credit line' USING ERRCODE = '23514';
        END IF;
        FOR line IN SELECT value FROM jsonb_array_elements(NEW.fiscal_snapshot->'lines') LOOP
          IF jsonb_typeof(line) IS DISTINCT FROM 'object'
              OR jsonb_typeof(line->'source_item_id') IS DISTINCT FROM 'number'
              OR (line->>'source_item_id') !~ '^[1-9][0-9]{0,18}$'
              OR jsonb_typeof(line->'quantity') IS DISTINCT FROM 'string'
              OR (line->>'quantity') !~ '^[0-9]{1,9}(\\.[0-9]{1,3})?$'
              OR jsonb_typeof(line->'base_cents') IS DISTINCT FROM 'number'
              OR (line->>'base_cents') !~ '^[0-9]+$'
              OR jsonb_typeof(line->'commercial_cents') IS DISTINCT FROM 'number'
              OR (line->>'commercial_cents') !~ '^[0-9]+$' THEN
            RAISE EXCEPTION 'Malformed B2C credit line' USING ERRCODE = '23514';
          END IF;
          quantity := (line->>'quantity')::numeric;
          SELECT count(*), min(value::text)::jsonb INTO match_count, source
            FROM jsonb_array_elements(invoice.fiscal_snapshot->'lines')
            WHERE value->>'source_item_id' = line->>'source_item_id';
          IF match_count <> 1 OR quantity <= 0
              OR (line->>'tax_rate_percent')::numeric IS DISTINCT FROM (source->>'tax_rate_percent')::numeric
              OR line->>'tax_treatment' IS DISTINCT FROM source->>'tax_treatment'
              OR line->'tax_legal_reference' IS DISTINCT FROM source->'tax_legal_reference'
              OR line->'item'->>'price_basis' IS DISTINCT FROM source->'item'->>'price_basis' THEN
            RAISE EXCEPTION 'B2C credit line does not match invoice' USING ERRCODE = '23514';
          END IF;
          SELECT COALESCE(sum((entry->>'quantity')::numeric), 0),
              COALESCE(sum((entry->>'base_cents')::numeric), 0),
              COALESCE(sum((entry->>'commercial_cents')::numeric), 0)
            INTO used_quantity, used_base, used_commercial
            FROM public.billing_documents d
            CROSS JOIN LATERAL jsonb_array_elements(d.fiscal_snapshot->'lines') entry
            WHERE d.original_invoice_id = invoice.id AND d.kind = 'credit'
              AND entry->>'source_item_id' = line->>'source_item_id';
          IF used_quantity + quantity > (source->>'quantity')::numeric
              OR used_base + (line->>'base_cents')::numeric > (source->>'base_cents')::numeric
              OR used_commercial + (line->>'commercial_cents')::numeric > (source->>'commercial_cents')::numeric THEN
            RAISE EXCEPTION 'B2C invoice line budget exceeded' USING ERRCODE = '23514';
          END IF;
          IF NEW.snapshot->>'format' = 'b2c_test_partial_credit_v1' THEN
            SELECT count(*), min((value->>'quantity')::numeric) INTO match_count, current_base
              FROM jsonb_array_elements(evidence.items)
              WHERE value->>'order_item_id' = line->>'source_item_id';
            IF match_count <> 1 THEN
              RAISE EXCEPTION 'B2C correction line mismatch' USING ERRCODE = '23514';
            END IF;
            SELECT COALESCE(sum((entry->>'quantity')::numeric), 0) INTO used_quantity
              FROM public.billing_documents d
              CROSS JOIN LATERAL jsonb_array_elements(d.fiscal_snapshot->'lines') entry
              WHERE d.original_invoice_id = invoice.id AND d.kind = 'credit'
                AND d.snapshot->>'handover_trace_id' = NEW.snapshot->>'handover_trace_id'
                AND entry->>'source_item_id' = line->>'source_item_id';
            IF used_quantity + quantity > current_base THEN
              RAISE EXCEPTION 'B2C declared correction quantity exceeded' USING ERRCODE = '23514';
            END IF;
          END IF;
        END LOOP;

        SELECT count(*), count(DISTINCT value->>'allocation_key') INTO match_count, distinct_count
          FROM jsonb_array_elements(NEW.fiscal_snapshot->'fees');
        IF match_count <> distinct_count THEN
          RAISE EXCEPTION 'Duplicate B2C credit fee' USING ERRCODE = '23514';
        END IF;
        FOR fee IN SELECT value FROM jsonb_array_elements(NEW.fiscal_snapshot->'fees') LOOP
          IF jsonb_typeof(fee) IS DISTINCT FROM 'object'
              OR jsonb_typeof(fee->'allocation_key') IS DISTINCT FROM 'string'
              OR jsonb_typeof(fee->'base_cents') IS DISTINCT FROM 'number'
              OR (fee->>'base_cents') !~ '^[0-9]+$'
              OR jsonb_typeof(fee->'commercial_cents') IS DISTINCT FROM 'number'
              OR (fee->>'commercial_cents') !~ '^[0-9]+$' THEN
            RAISE EXCEPTION 'Malformed B2C credit fee' USING ERRCODE = '23514';
          END IF;
          SELECT count(*), min(value::text)::jsonb INTO match_count, source
            FROM jsonb_array_elements(invoice.fiscal_snapshot->'fees')
            WHERE value->>'allocation_key' = fee->>'allocation_key';
          IF match_count <> 1
              OR (fee->>'tax_rate_percent')::numeric IS DISTINCT FROM (source->>'tax_rate_percent')::numeric
              OR fee->>'tax_treatment' IS DISTINCT FROM source->>'tax_treatment'
              OR fee->'tax_legal_reference' IS DISTINCT FROM source->'tax_legal_reference'
              OR fee->'item'->>'price_basis' IS DISTINCT FROM source->'item'->>'price_basis' THEN
            RAISE EXCEPTION 'B2C credit fee does not match invoice' USING ERRCODE = '23514';
          END IF;
          SELECT COALESCE(sum((entry->>'base_cents')::numeric), 0),
              COALESCE(sum((entry->>'commercial_cents')::numeric), 0)
            INTO used_base, used_commercial FROM public.billing_documents d
            CROSS JOIN LATERAL jsonb_array_elements(d.fiscal_snapshot->'fees') entry
            WHERE d.original_invoice_id = invoice.id AND d.kind = 'credit'
              AND entry->>'allocation_key' = fee->>'allocation_key';
          IF used_base + (fee->>'base_cents')::numeric > (source->>'base_cents')::numeric
              OR used_commercial + (fee->>'commercial_cents')::numeric > (source->>'commercial_cents')::numeric THEN
            RAISE EXCEPTION 'B2C invoice fee budget exceeded' USING ERRCODE = '23514';
          END IF;
        END LOOP;

        SELECT count(*), count(DISTINCT (value->>'tax_rate_percent')::numeric) INTO match_count, distinct_count
          FROM jsonb_array_elements(NEW.fiscal_snapshot->'totals'->'rates');
        IF match_count = 0 OR match_count <> distinct_count THEN
          RAISE EXCEPTION 'Duplicate or missing B2C tax rates' USING ERRCODE = '23514';
        END IF;
        current_base := 0;
        current_tax := 0;
        current_total := 0;
        FOR rate IN SELECT value FROM jsonb_array_elements(NEW.fiscal_snapshot->'totals'->'rates') LOOP
          IF jsonb_typeof(rate) IS DISTINCT FROM 'object'
              OR jsonb_typeof(rate->'tax_rate_percent') IS DISTINCT FROM 'string'
              OR jsonb_typeof(rate->'base_cents') IS DISTINCT FROM 'number'
              OR (rate->>'base_cents') !~ '^[0-9]+$'
              OR jsonb_typeof(rate->'tax_cents') IS DISTINCT FROM 'number'
              OR (rate->>'tax_cents') !~ '^[0-9]+$'
              OR jsonb_typeof(rate->'total_cents') IS DISTINCT FROM 'number'
              OR (rate->>'total_cents') !~ '^[0-9]+$' THEN
            RAISE EXCEPTION 'Malformed B2C tax rate' USING ERRCODE = '23514';
          END IF;
          rate_value := (rate->>'tax_rate_percent')::numeric;
          SELECT count(*), min(value::text)::jsonb INTO match_count, source_rate
            FROM jsonb_array_elements(invoice.fiscal_snapshot->'totals'->'rates')
            WHERE (value->>'tax_rate_percent')::numeric = rate_value;
          IF match_count <> 1 THEN
            RAISE EXCEPTION 'B2C tax rate not in invoice' USING ERRCODE = '23514';
          END IF;
          SELECT COALESCE(sum((entry->>'base_cents')::numeric), 0) INTO used_base
            FROM (
              SELECT value AS entry FROM jsonb_array_elements(NEW.fiscal_snapshot->'lines')
              UNION ALL SELECT value AS entry FROM jsonb_array_elements(NEW.fiscal_snapshot->'fees')
            ) entries WHERE (entry->>'tax_rate_percent')::numeric = rate_value;
          IF used_base <> (rate->>'base_cents')::numeric
              OR round(used_base * rate_value / 100) <> (rate->>'tax_cents')::numeric
              OR used_base + (rate->>'tax_cents')::numeric <> (rate->>'total_cents')::numeric THEN
            RAISE EXCEPTION 'Inconsistent B2C tax totals' USING ERRCODE = '23514';
          END IF;
          SELECT COALESCE(sum((entry->>'base_cents')::numeric), 0),
              COALESCE(sum((entry->>'tax_cents')::numeric), 0),
              COALESCE(sum((entry->>'total_cents')::numeric), 0)
            INTO used_base, used_tax, used_total FROM public.billing_documents d
            CROSS JOIN LATERAL jsonb_array_elements(d.fiscal_snapshot->'totals'->'rates') entry
            WHERE d.original_invoice_id = invoice.id AND d.kind = 'credit'
              AND (entry->>'tax_rate_percent')::numeric = rate_value;
          IF used_base + (rate->>'base_cents')::numeric > (source_rate->>'base_cents')::numeric
              OR used_tax + (rate->>'tax_cents')::numeric > (source_rate->>'tax_cents')::numeric
              OR used_total + (rate->>'total_cents')::numeric > (source_rate->>'total_cents')::numeric THEN
            RAISE EXCEPTION 'B2C invoice tax budget exceeded' USING ERRCODE = '23514';
          END IF;
          current_base := current_base + (rate->>'base_cents')::numeric;
          current_tax := current_tax + (rate->>'tax_cents')::numeric;
          current_total := current_total + (rate->>'total_cents')::numeric;
        END LOOP;
        IF current_base IS DISTINCT FROM (NEW.fiscal_snapshot->'totals'->>'base_cents')::numeric
            OR current_tax IS DISTINCT FROM (NEW.fiscal_snapshot->'totals'->>'tax_cents')::numeric
            OR current_total IS DISTINCT FROM (NEW.fiscal_snapshot->'totals'->>'total_cents')::numeric
            OR current_total IS DISTINCT FROM NEW.amount_cents THEN
          RAISE EXCEPTION 'B2C credit total mismatch' USING ERRCODE = '23514';
        END IF;
        SELECT count(DISTINCT entry->'item'->>'price_basis'), min(entry->'item'->>'price_basis'),
            COALESCE(sum((entry->>'commercial_cents')::numeric), 0)
          INTO basis_count, basis, current_commercial
          FROM (
            SELECT value AS entry FROM jsonb_array_elements(NEW.fiscal_snapshot->'lines')
            UNION ALL SELECT value AS entry FROM jsonb_array_elements(NEW.fiscal_snapshot->'fees')
          ) entries;
        IF basis_count <> 1 OR basis NOT IN ('ht', 'ttc') OR
            current_commercial <> (CASE WHEN basis = 'ht' THEN current_base ELSE current_total END) OR
            EXISTS (
              SELECT 1 FROM (
                SELECT value AS entry FROM jsonb_array_elements(NEW.fiscal_snapshot->'lines')
                UNION ALL SELECT value AS entry FROM jsonb_array_elements(NEW.fiscal_snapshot->'fees')
              ) entries
              WHERE entry->'item'->>'price_basis' IS DISTINCT FROM basis
                OR NOT EXISTS (
                  SELECT 1 FROM jsonb_array_elements(NEW.fiscal_snapshot->'totals'->'rates') rate_entry
                  WHERE (rate_entry->>'tax_rate_percent')::numeric = (entry->>'tax_rate_percent')::numeric
                )
            ) THEN
          RAISE EXCEPTION 'B2C commercial totals mismatch' USING ERRCODE = '23514';
        END IF;
        RETURN NEW;
      END;
      $function$;
      CREATE TRIGGER b2c_credit_budgets BEFORE INSERT ON public.billing_documents
        FOR EACH ROW EXECUTE FUNCTION public.guard_b2c_credit_budgets();
      ALTER TABLE public.billing_documents ENABLE ALWAYS TRIGGER b2c_credit_budgets;
    SQL
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end
