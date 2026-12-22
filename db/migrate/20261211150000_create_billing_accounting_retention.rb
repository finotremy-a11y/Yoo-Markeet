class CreateBillingAccountingRetention < ActiveRecord::Migration[8.1]
  def up
    execute <<~SQL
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
    enable_extension "btree_gist"
    add_index :billing_issuers, [ :id, :shop_id ], unique: true, name: "index_billing_issuer_owner_identity"

    create_table :billing_accounting_periods do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :billing_issuer_id, null: false
      t.date :starts_on, null: false
      t.date :closed_on
      t.datetime :confirmed_at
      t.bigint :confirmed_by_id
      t.string :evidence_reference
      t.string :change_reason
      t.timestamps
    end
    add_index :billing_accounting_periods, [ :id, :shop_id ], unique: true, name: "index_billing_period_identity"
    add_index :billing_accounting_periods, [ :billing_issuer_id, :starts_on ], unique: true, name: "index_billing_period_start"
    add_index :billing_accounting_periods, :confirmed_by_id
    add_foreign_key :billing_accounting_periods, :billing_issuers, column: [ :billing_issuer_id, :shop_id ],
      primary_key: [ :id, :shop_id ], name: "billing_period_issuer_fk"
    add_foreign_key :billing_accounting_periods, :users, column: :confirmed_by_id
    add_check_constraint :billing_accounting_periods, <<~SQL.squish, name: "billing_period_closure"
      (closed_on IS NULL AND confirmed_at IS NULL AND confirmed_by_id IS NULL AND evidence_reference IS NULL)
      OR (closed_on IS NOT NULL AND closed_on >= starts_on AND confirmed_at IS NOT NULL AND confirmed_by_id IS NOT NULL
          AND evidence_reference IS NOT NULL AND length(trim(evidence_reference)) > 0
          AND change_reason IS NOT NULL AND length(trim(change_reason)) > 0)
    SQL
    execute <<~SQL
      ALTER TABLE billing_accounting_periods ADD CONSTRAINT billing_period_no_overlap
      EXCLUDE USING gist (billing_issuer_id WITH =, daterange(starts_on, closed_on, '[]') WITH &&)
      WHERE (closed_on IS NOT NULL)
    SQL

    create_table :billing_accounting_period_events do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :billing_accounting_period_id, null: false
      t.bigint :actor_id, null: false
      t.string :action, null: false
      t.date :previous_closed_on
      t.date :closed_on, null: false
      t.string :reason, null: false
      t.string :evidence_reference, null: false
      t.timestamps
    end
    add_index :billing_accounting_period_events, [ :billing_accounting_period_id, :shop_id ], name: "index_billing_period_event_period"
    add_index :billing_accounting_period_events, :actor_id
    add_foreign_key :billing_accounting_period_events, :billing_accounting_periods,
      column: [ :billing_accounting_period_id, :shop_id ], primary_key: [ :id, :shop_id ], name: "billing_period_event_fk"
    add_foreign_key :billing_accounting_period_events, :users, column: :actor_id
    add_check_constraint :billing_accounting_period_events,
      "action IN ('close', 'correct') AND length(trim(reason)) > 0 AND length(trim(evidence_reference)) > 0",
      name: "billing_period_event_content"
    execute <<~SQL
      CREATE FUNCTION billing_accounting_period_history() RETURNS trigger
      LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
      BEGIN
        IF TG_OP = 'UPDATE' AND
          (OLD.shop_id, OLD.billing_issuer_id, OLD.starts_on) IS DISTINCT FROM
          (NEW.shop_id, NEW.billing_issuer_id, NEW.starts_on) THEN
          RAISE EXCEPTION 'Accounting period identity cannot be changed' USING ERRCODE = '23514';
        END IF;
        IF TG_OP = 'UPDATE' AND OLD.closed_on IS NOT NULL AND NEW.closed_on IS NULL THEN
          RAISE EXCEPTION 'Verified closure cannot be cleared' USING ERRCODE = '23514';
        END IF;
        IF NEW.closed_on IS NOT NULL AND (TG_OP = 'INSERT' OR
          (OLD.closed_on, OLD.confirmed_at, OLD.confirmed_by_id, OLD.evidence_reference, OLD.change_reason)
          IS DISTINCT FROM
          (NEW.closed_on, NEW.confirmed_at, NEW.confirmed_by_id, NEW.evidence_reference, NEW.change_reason)) THEN
          INSERT INTO public.billing_accounting_period_events
            (shop_id, billing_accounting_period_id, actor_id, action, previous_closed_on,
             closed_on, reason, evidence_reference, created_at, updated_at)
          VALUES
            (NEW.shop_id, NEW.id, NEW.confirmed_by_id, CASE WHEN TG_OP = 'INSERT' OR OLD.closed_on IS NULL
              THEN 'close' ELSE 'correct' END, CASE WHEN TG_OP = 'INSERT' THEN NULL ELSE OLD.closed_on END,
             NEW.closed_on, NEW.change_reason, NEW.evidence_reference, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP);
        END IF;
        RETURN NEW;
      END;
      $$;
      CREATE TRIGGER billing_accounting_period_history AFTER INSERT OR UPDATE ON billing_accounting_periods
      FOR EACH ROW EXECUTE FUNCTION billing_accounting_period_history();
      REVOKE INSERT, UPDATE, DELETE ON billing_accounting_period_events FROM PUBLIC;
      GRANT USAGE ON SCHEMA public TO billing_history_writer;
      GRANT INSERT ON billing_accounting_period_events TO billing_history_writer;
      GRANT USAGE, SELECT ON SEQUENCE billing_accounting_period_events_id_seq TO billing_history_writer;
      ALTER FUNCTION billing_accounting_period_history() OWNER TO billing_history_writer;
    SQL

    add_column :billing_documents, :issued_on, :date
    add_check_constraint :billing_documents, "issued_on IS NOT NULL", name: "billing_document_issued_on", validate: false
    add_index :billing_documents, [ :billing_issuer_id, :issued_on ], name: "index_billing_document_period"

    create_table :delivery_note_buyer_attributions do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :delivery_note_id, null: false
      t.bigint :user_id, null: false
      t.timestamps
    end
    add_index :delivery_note_buyer_attributions, [ :shop_id, :delivery_note_id ], unique: true, name: "index_delivery_note_buyer_unique"
    add_index :delivery_note_buyer_attributions, :user_id
    add_foreign_key :delivery_note_buyer_attributions, :delivery_notes, column: [ :delivery_note_id, :shop_id ],
      primary_key: [ :id, :shop_id ], name: "delivery_note_buyer_note_fk"
    add_foreign_key :delivery_note_buyer_attributions, :billing_document_deliveries, column: [ :shop_id, :delivery_note_id ],
      primary_key: [ :shop_id, :delivery_note_id ], name: "delivery_note_buyer_billed_fk"
    add_foreign_key :delivery_note_buyer_attributions, :users
    execute <<~SQL
      CREATE FUNCTION guard_delivery_note_buyer_attribution() RETURNS trigger
      LANGUAGE plpgsql AS $$
      DECLARE source_user_id bigint;
      BEGIN
        IF TG_OP = 'UPDATE' THEN
          RAISE EXCEPTION 'Attribution is immutable' USING ERRCODE = '55000';
        END IF;
        SELECT o.user_id INTO source_user_id FROM delivery_notes n
        JOIN orders o ON o.id = n.order_id AND o.shop_id = n.shop_id
        WHERE n.id = NEW.delivery_note_id AND n.shop_id = NEW.shop_id FOR SHARE OF o;
        IF source_user_id IS NULL OR source_user_id <> NEW.user_id THEN
          RAISE EXCEPTION 'Attribution does not match the source buyer' USING ERRCODE = '23514';
        END IF;
        RETURN NEW;
      END;
      $$;
      CREATE TRIGGER delivery_note_buyer_attribution_guard BEFORE INSERT OR UPDATE ON delivery_note_buyer_attributions
      FOR EACH ROW EXECUTE FUNCTION guard_delivery_note_buyer_attribution();
      REVOKE DELETE ON delivery_note_buyer_attributions FROM PUBLIC;
    SQL
  end

  def down
    drop_table :delivery_note_buyer_attributions
    execute "DROP FUNCTION guard_delivery_note_buyer_attribution()"
    remove_index :billing_documents, name: "index_billing_document_period"
    remove_check_constraint :billing_documents, name: "billing_document_issued_on"
    remove_column :billing_documents, :issued_on
    execute "DROP TRIGGER billing_accounting_period_history ON billing_accounting_periods"
    execute "DROP FUNCTION billing_accounting_period_history()"
    drop_table :billing_accounting_period_events
    drop_table :billing_accounting_periods
    remove_index :billing_issuers, name: "index_billing_issuer_owner_identity"
  end
end
