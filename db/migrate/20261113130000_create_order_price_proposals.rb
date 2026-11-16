class CreateOrderPriceProposals < ActiveRecord::Migration[8.1]
  def change
    add_index :order_items, [ :id, :shop_id, :order_id ], unique: true,
      name: "index_order_items_on_identity"

    create_table :order_price_proposals do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :order_id, null: false
      t.bigint :order_item_id, null: false
      t.string :status, null: false, default: "pending"
      t.integer :old_unit_price_cents, null: false
      t.integer :new_unit_price_cents, null: false
      t.bigint :old_line_total_cents, null: false
      t.bigint :new_line_total_cents, null: false
      t.jsonb :old_price_rule, null: false
      t.timestamps
    end
    add_index :order_price_proposals, [ :shop_id, :order_id ]
    add_index :order_price_proposals, [ :id, :shop_id, :order_id ], unique: true,
      name: "index_order_price_proposals_on_identity"
    add_index :order_price_proposals, :order_item_id
    add_index :order_price_proposals, :order_id, unique: true, where: "status = 'pending'",
      name: "index_one_pending_price_proposal_per_order"
    add_foreign_key :order_price_proposals, :orders, column: [ :order_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_foreign_key :order_price_proposals, :order_items,
      column: [ :order_item_id, :shop_id, :order_id ], primary_key: [ :id, :shop_id, :order_id ],
      name: "fk_order_price_proposals_item_identity"
    add_check_constraint :order_price_proposals, "status IN ('pending', 'accepted', 'denied', 'voided')",
      name: "order_price_proposals_status_check"
    add_check_constraint :order_price_proposals,
      "old_unit_price_cents >= 0 AND new_unit_price_cents >= 0 AND old_line_total_cents >= 0 AND new_line_total_cents >= 0 AND old_unit_price_cents <> new_unit_price_cents",
      name: "order_price_proposals_values_check"
    add_reference :order_events, :order_price_proposal
    add_foreign_key :order_events, :order_price_proposals,
      column: [ :order_price_proposal_id, :shop_id, :order_id ], primary_key: [ :id, :shop_id, :order_id ],
      name: "fk_order_events_price_proposal_identity"
  end
end
