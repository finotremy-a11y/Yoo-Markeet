require_relative "../../lib/billing_isolated_schema_guard"

class CreateBillingEmailEnqueueReservations < ActiveRecord::Migration[8.1]
  def up
    BillingIsolatedSchemaGuard.verify!

    create_table :billing_email_enqueue_reservations do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :billing_document_id, null: false
      t.bigint :billing_email_delivery_id, null: false
      t.bigint :billing_execution_authorization_id, null: false
      t.uuid :job_uuid, null: false
      t.datetime :enqueue_reserved_at
      t.datetime :started_at
      t.datetime :created_at, null: false
    end
    add_index :billing_email_enqueue_reservations, :billing_execution_authorization_id, unique: true,
      name: "index_billing_enqueue_reservations_authorization"
    add_index :billing_email_enqueue_reservations, :job_uuid, unique: true,
      name: "index_billing_enqueue_reservations_job"
    add_index :billing_email_enqueue_reservations, [ :shop_id, :enqueue_reserved_at ],
      where: "enqueue_reserved_at IS NOT NULL", name: "index_billing_enqueue_reservations_scan"
    add_foreign_key :billing_email_enqueue_reservations, :billing_execution_authorizations,
      column: [ :billing_execution_authorization_id, :shop_id, :billing_document_id, :billing_email_delivery_id ],
      primary_key: [ :id, :shop_id, :billing_document_id, :billing_email_delivery_id ],
      name: "fk_billing_enqueue_reservation_authorization"
    add_check_constraint :billing_email_enqueue_reservations,
      "started_at IS NULL OR enqueue_reserved_at IS NOT NULL", name: "billing_enqueue_start_requires_reservation"

    execute <<~SQL
      CREATE FUNCTION public.guard_billing_email_enqueue_reservation() RETURNS trigger
      LANGUAGE plpgsql AS $$
      BEGIN
        IF TG_OP = 'INSERT' THEN
          IF NEW.enqueue_reserved_at IS NOT NULL OR NEW.started_at IS NOT NULL THEN
            RAISE EXCEPTION 'new billing email enqueue reservation is already marked' USING ERRCODE = '55000';
          END IF;
          RETURN NEW;
        END IF;
        IF TG_OP = 'DELETE' THEN
          RAISE EXCEPTION 'billing email enqueue reservations cannot be deleted' USING ERRCODE = '55000';
        END IF;
        IF ROW(NEW.id, NEW.shop_id, NEW.billing_document_id, NEW.billing_email_delivery_id,
               NEW.billing_execution_authorization_id, NEW.job_uuid, NEW.created_at)
           IS DISTINCT FROM
           ROW(OLD.id, OLD.shop_id, OLD.billing_document_id, OLD.billing_email_delivery_id,
               OLD.billing_execution_authorization_id, OLD.job_uuid, OLD.created_at)
           OR (OLD.enqueue_reserved_at IS NOT NULL AND NEW.enqueue_reserved_at IS DISTINCT FROM OLD.enqueue_reserved_at)
           OR (OLD.started_at IS NOT NULL AND NEW.started_at IS DISTINCT FROM OLD.started_at)
           OR (NEW.enqueue_reserved_at IS DISTINCT FROM OLD.enqueue_reserved_at
               AND NEW.started_at IS DISTINCT FROM OLD.started_at) THEN
          RAISE EXCEPTION 'billing email enqueue reservation is immutable' USING ERRCODE = '55000';
        END IF;
        RETURN NEW;
      END;
      $$
    SQL
    execute <<~SQL
      CREATE TRIGGER billing_email_enqueue_reservation_guard
      BEFORE INSERT OR UPDATE OR DELETE ON public.billing_email_enqueue_reservations
      FOR EACH ROW EXECUTE FUNCTION public.guard_billing_email_enqueue_reservation()
    SQL
    execute <<~SQL
      CREATE TRIGGER billing_email_enqueue_reservation_no_truncate
      BEFORE TRUNCATE ON public.billing_email_enqueue_reservations
      FOR EACH STATEMENT EXECUTE FUNCTION public.prevent_billing_record_mutation()
    SQL
    execute "ALTER TABLE public.billing_email_enqueue_reservations ENABLE ALWAYS TRIGGER billing_email_enqueue_reservation_guard"
    execute "ALTER TABLE public.billing_email_enqueue_reservations ENABLE ALWAYS TRIGGER billing_email_enqueue_reservation_no_truncate"
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end
