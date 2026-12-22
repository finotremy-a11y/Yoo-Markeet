require_relative "../../lib/billing_isolated_schema_guard"

class CreateBillingB2bSyntheticIssuances < ActiveRecord::Migration[8.1]
  def change
    BillingIsolatedSchemaGuard.verify!
    raise "Synthetic retention requires explicit test opt-in" unless ENV["BILLING_B2B_SYNTHETIC_RETENTION_TEST"] == "1"

    create_table :billing_b2b_synthetic_issuances do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :billing_document_id, null: false
      t.bigint :delivery_note_id, null: false
      t.datetime :marked_at, null: false
      t.datetime :source_detached_at
      t.timestamps
    end
    add_index :billing_b2b_synthetic_issuances, [ :shop_id, :delivery_note_id ], unique: true,
      name: "index_b2b_synthetic_issuance_note"
    add_index :billing_b2b_synthetic_issuances, [ :billing_document_id, :shop_id, :delivery_note_id ],
      name: "index_b2b_synthetic_issuance_delivery"
    add_foreign_key :billing_b2b_synthetic_issuances, :billing_document_deliveries,
      column: [ :billing_document_id, :shop_id, :delivery_note_id ],
      primary_key: [ :billing_document_id, :shop_id, :delivery_note_id ],
      name: "fk_b2b_synthetic_issuance_delivery"
    add_check_constraint :billing_b2b_synthetic_issuances,
      "source_detached_at IS NULL OR source_detached_at >= marked_at", name: "b2b_synthetic_detachment_time"
  end
end
