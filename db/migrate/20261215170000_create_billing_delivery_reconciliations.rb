class CreateBillingDeliveryReconciliations < ActiveRecord::Migration[8.1]
  def up
    add_index :billing_incidents, [ :id, :shop_id, :billing_email_delivery_id ], unique: true,
      name: "index_billing_incidents_on_delivery_identity"
    add_index :billing_email_delivery_events, [ :id, :shop_id, :billing_email_delivery_id ], unique: true,
      name: "index_billing_email_events_on_identity"
    create_table :billing_delivery_observations do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :billing_email_delivery_id, null: false
      t.string :kind, null: false
      t.string :source_key, null: false
      t.timestamps
    end
    add_foreign_key :billing_delivery_observations, :billing_email_deliveries,
      column: [ :billing_email_delivery_id, :shop_id ], primary_key: [ :id, :shop_id ],
      name: "fk_billing_observations_delivery"
    add_index :billing_delivery_observations, [ :shop_id, :billing_email_delivery_id, :kind, :source_key ], unique: true,
      name: "index_billing_observations_on_source"
    add_check_constraint :billing_delivery_observations, "kind IN ('job_failed', 'delivery_uncertain')",
      name: "billing_observations_kind"
    create_table :billing_delivery_reconciliations do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :billing_incident_id, null: false
      t.bigint :billing_email_delivery_id, null: false
      t.bigint :billing_email_delivery_event_id
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.string :outcome, null: false
      t.string :evidence_reference, limit: 200
      t.bigint :observation_watermark, null: false
      t.uuid :request_key, null: false
      t.datetime :decided_at, null: false
      t.timestamps
    end
    add_foreign_key :billing_delivery_reconciliations, :billing_incidents,
      column: [ :billing_incident_id, :shop_id, :billing_email_delivery_id ],
      primary_key: [ :id, :shop_id, :billing_email_delivery_id ], name: "fk_billing_reconciliation_incident"
    add_foreign_key :billing_delivery_reconciliations, :billing_email_delivery_events,
      column: [ :billing_email_delivery_event_id, :shop_id, :billing_email_delivery_id ],
      primary_key: [ :id, :shop_id, :billing_email_delivery_id ], name: "fk_billing_reconciliation_event"
    add_index :billing_delivery_reconciliations, [ :shop_id, :billing_email_delivery_id, :decided_at, :id ],
      name: "index_billing_reconciliations_on_delivery"
    add_index :billing_delivery_reconciliations, [ :shop_id, :request_key ], unique: true,
      name: "index_billing_reconciliations_on_request"
    add_check_constraint :billing_delivery_reconciliations, "outcome IN ('accepted', 'not_sent', 'indeterminate')",
      name: "billing_reconciliations_outcome"
    add_check_constraint :billing_delivery_reconciliations, "observation_watermark >= 0",
      name: "billing_reconciliations_watermark"
    %w[billing_delivery_observations billing_delivery_reconciliations].each do |table|
      execute "CREATE TRIGGER #{table}_immutable BEFORE UPDATE OR DELETE ON #{table} " \
        "FOR EACH ROW EXECUTE FUNCTION prevent_billing_record_mutation()"
    end
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end
