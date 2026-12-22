require_relative "../../lib/billing_followup_migration_guard"

class CreateBillingB2cFollowups < ActiveRecord::Migration[8.1]
  def up
    BillingFollowupMigrationGuard.verify!(pool: connection_pool)

    create_table :billing_b2c_followups do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :order_id, null: false
      t.bigint :handover_event_id, null: false
      t.datetime :created_at, precision: 6, null: false, default: -> { "clock_timestamp()" }
    end
    add_index :billing_b2c_followups, [ :shop_id, :order_id ], unique: true, name: "b2c_followup_order_unique"
    add_index :billing_b2c_followups, [ :id, :shop_id, :order_id ], unique: true, name: "b2c_followup_identity"
    add_index :billing_b2c_followups, [ :order_id, :shop_id ], name: "b2c_followup_order_fk_idx"
    add_index :billing_b2c_followups, [ :handover_event_id, :shop_id, :order_id ], name: "b2c_followup_handover_fk_idx"
    add_index :billing_b2c_followups, [ :shop_id, :created_at, :id ], name: "b2c_followup_listing"
    add_foreign_key :billing_b2c_followups, :orders,
      column: [ :order_id, :shop_id ], primary_key: [ :id, :shop_id ], name: "b2c_followup_order_fk"
    add_foreign_key :billing_b2c_followups, :billing_b2c_handover_events,
      column: [ :handover_event_id, :shop_id, :order_id ], primary_key: [ :id, :shop_id, :order_id ],
      name: "b2c_followup_handover_fk"
    add_check_constraint :billing_b2c_followups, "isfinite(created_at)", name: "b2c_followup_created_at"

    create_table :billing_b2c_followup_evaluations do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :order_id, null: false
      t.bigint :followup_id, null: false
      t.bigint :handover_event_id, null: false
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.uuid :request_key, null: false
      t.string :request_digest, limit: 64, null: false
      t.string :result, null: false
      t.text :blocker_codes, array: true, null: false
      t.datetime :created_at, precision: 6, null: false, default: -> { "clock_timestamp()" }
    end
    add_index :billing_b2c_followup_evaluations, [ :shop_id, :request_key ], unique: true, name: "b2c_followup_eval_request"
    add_index :billing_b2c_followup_evaluations, [ :shop_id, :followup_id, :created_at, :id ], name: "b2c_followup_eval_listing"
    add_index :billing_b2c_followup_evaluations, [ :followup_id, :shop_id, :order_id ], name: "b2c_followup_eval_followup_fk_idx"
    add_index :billing_b2c_followup_evaluations, [ :handover_event_id, :shop_id, :order_id ], name: "b2c_followup_eval_handover_fk_idx"
    add_foreign_key :billing_b2c_followup_evaluations, :billing_b2c_followups,
      column: [ :followup_id, :shop_id, :order_id ], primary_key: [ :id, :shop_id, :order_id ],
      name: "b2c_followup_eval_followup_fk"
    add_foreign_key :billing_b2c_followup_evaluations, :billing_b2c_handover_events,
      column: [ :handover_event_id, :shop_id, :order_id ], primary_key: [ :id, :shop_id, :order_id ],
      name: "b2c_followup_eval_handover_fk"
    add_check_constraint :billing_b2c_followup_evaluations, "request_digest ~ '^[0-9a-f]{64}$'",
      name: "b2c_followup_eval_digest"
    add_check_constraint :billing_b2c_followup_evaluations, "isfinite(created_at)",
      name: "b2c_followup_eval_created_at"
    add_check_constraint :billing_b2c_followup_evaluations, <<~SQL.squish, name: "b2c_followup_eval_result"
      CASE
        WHEN coalesce(array_ndims(blocker_codes), 1) <> 1 THEN false
        WHEN array_position(blocker_codes, NULL) IS NOT NULL THEN false
        ELSE blocker_codes <@ ARRAY['customer_kind', 'sale_country', 'destination', 'confirmation',
          'handover', 'fiscal', 'issuer', 'order_change', 'technical', 'unsupported']::text[]
          AND ((result = 'blocked' AND cardinality(blocker_codes) BETWEEN 1 AND 10)
            OR (result IN ('eligible', 'not_requested') AND cardinality(blocker_codes) = 0))
      END
    SQL

    execute <<~SQL
      CREATE FUNCTION public.set_b2c_followup_created_at() RETURNS trigger
      LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $function$
      BEGIN
        NEW.created_at := clock_timestamp();
        RETURN NEW;
      END;
      $function$;
    SQL
    %w[billing_b2c_followups billing_b2c_followup_evaluations].each do |table|
      execute <<~SQL
        CREATE TRIGGER #{table}_timestamp
          BEFORE INSERT ON public.#{table}
          FOR EACH ROW EXECUTE FUNCTION public.set_b2c_followup_created_at();
        CREATE TRIGGER #{table}_immutable
          BEFORE UPDATE OR DELETE ON public.#{table}
          FOR EACH ROW EXECUTE FUNCTION public.prevent_billing_record_mutation();
        CREATE TRIGGER #{table}_no_truncate
          BEFORE TRUNCATE ON public.#{table}
          FOR EACH STATEMENT EXECUTE FUNCTION public.prevent_billing_record_mutation();
        ALTER TABLE public.#{table} ENABLE ALWAYS TRIGGER #{table}_timestamp;
        ALTER TABLE public.#{table} ENABLE ALWAYS TRIGGER #{table}_immutable;
        ALTER TABLE public.#{table} ENABLE ALWAYS TRIGGER #{table}_no_truncate;
        REVOKE UPDATE, DELETE, TRUNCATE ON public.#{table} FROM PUBLIC;
        DO $$
        BEGIN
          IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'billing_app') THEN
            REVOKE UPDATE, DELETE, TRUNCATE ON public.#{table} FROM billing_app;
          END IF;
        END;
        $$;
      SQL
    end
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end
