class CreateInvoiceDrafts < ActiveRecord::Migration[8.1]
  def change
    add_index :delivery_notes, [ :id, :shop_id ], unique: true
    add_index :delivery_notes, [ :shop_id, :professional_customer_id, :delivered_at ], name: "index_delivery_notes_monthly_selection"

    create_table :invoice_drafts do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :professional_customer_id
      t.date :month, null: false
      t.string :status, null: false, default: "preparing"
      t.integer :version_count, null: false, default: 0
      t.datetime :abandoned_at
      t.string :preparation_key, null: false
      t.timestamps
    end
    add_index :invoice_drafts, [ :id, :shop_id ], unique: true
    add_index :invoice_drafts, :professional_customer_id
    add_index :invoice_drafts, [ :shop_id, :month ]
    add_index :invoice_drafts, [ :shop_id, :preparation_key ], unique: true
    add_foreign_key :invoice_drafts, :professional_customers,
      column: [ :professional_customer_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_check_constraint :invoice_drafts, "EXTRACT(DAY FROM month) = 1", name: "invoice_drafts_month_check"
    add_check_constraint :invoice_drafts,
      "(status = 'preparing' AND version_count = 0 AND abandoned_at IS NULL) OR " \
      "(status = 'generated' AND version_count > 0 AND abandoned_at IS NULL) OR " \
      "(status = 'abandoned' AND abandoned_at IS NOT NULL AND version_count >= 0)",
      name: "invoice_drafts_state_check"

    create_table :invoice_draft_deliveries do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :invoice_draft_id, null: false
      t.bigint :delivery_note_id, null: false
      t.datetime :released_at
      t.timestamps
    end
    add_index :invoice_draft_deliveries, :invoice_draft_id
    add_index :invoice_draft_deliveries, :delivery_note_id, unique: true, where: "released_at IS NULL",
      name: "index_one_active_invoice_selection_per_note"
    add_index :invoice_draft_deliveries, [ :invoice_draft_id, :delivery_note_id ], unique: true,
      name: "index_invoice_selection_identity"
    add_foreign_key :invoice_draft_deliveries, :invoice_drafts,
      column: [ :invoice_draft_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_foreign_key :invoice_draft_deliveries, :delivery_notes,
      column: [ :delivery_note_id, :shop_id ], primary_key: [ :id, :shop_id ]

    create_table :invoice_draft_versions do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :invoice_draft_id, null: false
      t.integer :number, null: false
      t.string :generation_key, null: false
      t.jsonb :snapshot, null: false
      t.datetime :redacted_at
      t.timestamps
    end
    add_index :invoice_draft_versions, [ :id, :shop_id, :invoice_draft_id ], unique: true,
      name: "index_invoice_versions_identity"
    add_index :invoice_draft_versions, [ :invoice_draft_id, :number ], unique: true
    add_index :invoice_draft_versions, [ :invoice_draft_id, :generation_key ], unique: true,
      name: "index_invoice_versions_generation_key"
    add_foreign_key :invoice_draft_versions, :invoice_drafts,
      column: [ :invoice_draft_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_check_constraint :invoice_draft_versions, "number > 0 AND jsonb_typeof(snapshot) = 'object'",
      name: "invoice_versions_content_check"

    create_table :invoice_draft_events do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :invoice_draft_id, null: false
      t.bigint :invoice_draft_version_id
      t.references :actor, null: true, foreign_key: { to_table: :users }
      t.string :action, null: false
      t.timestamps
    end
    add_index :invoice_draft_events, [ :invoice_draft_id, :id ]
    add_index :invoice_draft_events, :invoice_draft_version_id
    add_foreign_key :invoice_draft_events, :invoice_drafts,
      column: [ :invoice_draft_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_foreign_key :invoice_draft_events, :invoice_draft_versions,
      column: [ :invoice_draft_version_id, :shop_id, :invoice_draft_id ], primary_key: [ :id, :shop_id, :invoice_draft_id ]
    add_check_constraint :invoice_draft_events,
      "(action = 'generate' AND invoice_draft_version_id IS NOT NULL) OR " \
      "(action IN ('prepare', 'abandon') AND invoice_draft_version_id IS NULL)", name: "invoice_draft_events_action_check"
  end
end
