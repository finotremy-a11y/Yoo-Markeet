class ExtendFulfillmentPlanning < ActiveRecord::Migration[8.1]
  def change
    add_column :fulfillment_points, :instructions, :text, null: false, default: ""
    add_column :orders, :fulfillment_revision, :integer, null: false, default: 0
    add_check_constraint :orders, "fulfillment_revision >= 0", name: "orders_fulfillment_revision_nonnegative"

    create_table :order_fulfillment_proposals do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :order_id, null: false
      t.bigint :source_slot_id
      t.bigint :target_slot_id
      t.integer :source_revision, null: false
      t.jsonb :original_fulfillment, null: false
      t.jsonb :proposed_fulfillment, null: false
      t.datetime :final_fulfillment_at, null: false
      t.text :reason
      t.string :status, null: false, default: "pending"
      t.datetime :resolved_at
      t.timestamps
    end
    add_index :order_fulfillment_proposals, [ :shop_id, :order_id ]
    add_index :order_fulfillment_proposals, :order_id, unique: true, where: "status = 'pending'",
      name: "index_one_pending_fulfillment_proposal"
    add_index :order_fulfillment_proposals, [ :id, :shop_id, :order_id ], unique: true,
      name: "index_fulfillment_proposals_identity"
    add_foreign_key :order_fulfillment_proposals, :orders,
      column: [ :order_id, :shop_id ], primary_key: [ :id, :shop_id ]
    %i[source_slot_id target_slot_id].each do |column|
      add_index :order_fulfillment_proposals, column
      add_foreign_key :order_fulfillment_proposals, :fulfillment_slots,
        column: [ column, :shop_id ], primary_key: [ :id, :shop_id ]
    end
    add_check_constraint :order_fulfillment_proposals,
      "status IN ('pending', 'accepted', 'denied', 'withdrawn', 'voided')", name: "fulfillment_proposals_status"
    add_check_constraint :order_fulfillment_proposals,
      "(status = 'pending' AND resolved_at IS NULL) OR (status <> 'pending' AND resolved_at IS NOT NULL)",
      name: "fulfillment_proposals_resolution"
    add_reference :order_events, :order_fulfillment_proposal
    add_foreign_key :order_events, :order_fulfillment_proposals,
      column: [ :order_fulfillment_proposal_id, :shop_id, :order_id ], primary_key: [ :id, :shop_id, :order_id ],
      name: "fk_order_events_fulfillment_proposal"

    create_table :fulfillment_configuration_events do |t|
      t.references :shop, null: false, foreign_key: true
      t.string :record_type, null: false
      t.bigint :record_id, null: false
      t.jsonb :changed_fields, null: false
      t.timestamps
    end
    add_index :fulfillment_configuration_events, [ :shop_id, :record_type, :record_id ],
      name: "index_fulfillment_configuration_events_record"
  end
end
