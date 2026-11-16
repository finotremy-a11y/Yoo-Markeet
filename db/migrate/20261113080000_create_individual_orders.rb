class CreateIndividualOrders < ActiveRecord::Migration[8.1]
  def change
    add_index :stock_reservations, [ :id, :shop_id, :product_id ], unique: true,
      name: "index_stock_reservations_on_id_shop_product"

    create_table :orders do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :user, null: false, foreign_key: true
      t.references :fulfillment_slot, null: false
      t.string :submission_key, null: false
      t.string :summary_digest, null: false
      t.jsonb :summary, null: false
      t.string :status, null: false, default: "submitted"
      t.string :payment_status, null: false, default: "pending"
      t.bigint :subtotal_cents, null: false
      t.bigint :fee_cents, null: false
      t.bigint :total_cents, null: false
      t.timestamps
    end
    add_index :orders, [ :id, :shop_id ], unique: true
    add_index :orders, [ :shop_id, :user_id, :submission_key ], unique: true, name: "index_orders_on_submission"
    add_index :orders, [ :shop_id, :fulfillment_slot_id, :status ], name: "index_orders_on_slot_status"
    add_foreign_key :orders, :fulfillment_slots, column: [ :fulfillment_slot_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_check_constraint :orders, "subtotal_cents >= 0 AND fee_cents >= 0 AND total_cents = subtotal_cents + fee_cents",
      name: "orders_totals_check"
    add_check_constraint :orders, "status = 'submitted' AND payment_status = 'pending'", name: "orders_initial_states_check"

    create_table :order_items do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :order, null: false
      t.references :product, null: false
      t.references :stock_reservation
      t.decimal :quantity, precision: 12, scale: 3, null: false
      t.string :product_name, null: false
      t.string :unit_code, null: false
      t.decimal :minimum_quantity, precision: 12, scale: 3, null: false
      t.decimal :quantity_step, precision: 12, scale: 3, null: false
      t.integer :unit_price_cents, null: false
      t.bigint :line_total_cents, null: false
      t.jsonb :price_rule, null: false
      t.timestamps
    end
    add_index :order_items, [ :order_id, :product_id ], unique: true
    add_index :order_items, :stock_reservation_id, unique: true, where: "stock_reservation_id IS NOT NULL",
      name: "index_order_items_on_unique_reservation"
    add_foreign_key :order_items, :orders, column: [ :order_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_foreign_key :order_items, :products, column: [ :product_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_foreign_key :order_items, :stock_reservations,
      column: [ :stock_reservation_id, :shop_id, :product_id ], primary_key: [ :id, :shop_id, :product_id ]
    add_check_constraint :order_items, "quantity > 0 AND minimum_quantity > 0 AND quantity_step > 0 AND unit_price_cents >= 0 AND line_total_cents >= 0",
      name: "order_items_values_check"
  end
end
