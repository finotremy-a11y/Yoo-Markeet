class AddProductPricingAndStock < ActiveRecord::Migration[8.1]
  def change
    add_column :products, :unit_code, :string
    add_column :products, :minimum_quantity, :decimal, precision: 12, scale: 3
    add_column :products, :quantity_step, :decimal, precision: 12, scale: 3
    add_check_constraint :products, "unit_code IS NULL OR unit_code IN ('piece', 'bunch', 'basket', 'bottle', 'jar', 'bag', 'box', 'dozen', 'kg', 'g', 'L', 'mL')", name: "products_unit_code_check"
    add_check_constraint :products, "(minimum_quantity IS NULL OR minimum_quantity > 0) AND (quantity_step IS NULL OR quantity_step > 0)", name: "products_quantity_rules_positive"

    create_table :product_price_rules do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :product, null: false, foreign_key: false
      t.references :created_by, null: false, foreign_key: { to_table: :users }
      t.string :customer_type
      t.decimal :minimum_quantity, precision: 12, scale: 3
      t.integer :price_cents, null: false
      t.datetime :superseded_at
      t.timestamps
    end
    add_foreign_key :product_price_rules, :products, column: [ :product_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_check_constraint :product_price_rules, "customer_type IS NULL OR customer_type IN ('individual', 'professional', 'group')", name: "product_price_rules_customer_type_check"
    add_check_constraint :product_price_rules, "minimum_quantity IS NULL OR minimum_quantity > 0", name: "product_price_rules_minimum_quantity_check"
    add_check_constraint :product_price_rules, "price_cents >= 0", name: "product_price_rules_price_nonnegative"
    add_index :product_price_rules, :product_id, unique: true,
      where: "customer_type IS NULL AND minimum_quantity IS NULL AND superseded_at IS NULL",
      name: "index_active_base_price_rule"
    add_index :product_price_rules, [ :product_id, :customer_type ], unique: true,
      where: "customer_type IS NOT NULL AND minimum_quantity IS NULL AND superseded_at IS NULL",
      name: "index_active_customer_price_rule"
    add_index :product_price_rules, [ :product_id, :minimum_quantity ], unique: true,
      where: "customer_type IS NULL AND minimum_quantity IS NOT NULL AND superseded_at IS NULL",
      name: "index_active_quantity_price_rule"
    add_index :product_price_rules, [ :product_id, :customer_type, :minimum_quantity ], unique: true,
      where: "customer_type IS NOT NULL AND minimum_quantity IS NOT NULL AND superseded_at IS NULL",
      name: "index_active_combined_price_rule"

    create_table :product_inventories do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :product, null: false, foreign_key: false, index: { unique: true }
      t.decimal :on_hand_quantity, precision: 12, scale: 3, null: false, default: 0
      t.decimal :reserved_quantity, precision: 12, scale: 3, null: false, default: 0
      t.decimal :allocated_quantity, precision: 12, scale: 3, null: false, default: 0
      t.decimal :low_stock_threshold, precision: 12, scale: 3
      t.timestamps
    end
    add_index :product_inventories, [ :id, :shop_id ], unique: true
    add_foreign_key :product_inventories, :products, column: [ :product_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_check_constraint :product_inventories, "on_hand_quantity >= 0 AND reserved_quantity >= 0 AND allocated_quantity >= 0", name: "product_inventories_quantities_nonnegative"
    add_check_constraint :product_inventories, "reserved_quantity + allocated_quantity <= on_hand_quantity", name: "product_inventories_commitments_within_stock"
    add_check_constraint :product_inventories, "low_stock_threshold IS NULL OR low_stock_threshold >= 0", name: "product_inventories_threshold_nonnegative"

    create_table :stock_reservations do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :product, null: false, foreign_key: false
      t.references :product_inventory, null: false, foreign_key: false
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.string :idempotency_key, null: false
      t.decimal :quantity, precision: 12, scale: 3, null: false
      t.string :status, null: false, default: "reserved"
      t.timestamps
    end
    add_foreign_key :stock_reservations, :products, column: [ :product_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_foreign_key :stock_reservations, :product_inventories, column: [ :product_inventory_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_check_constraint :stock_reservations, "quantity > 0", name: "stock_reservations_quantity_positive"
    add_check_constraint :stock_reservations, "status IN ('reserved', 'allocated', 'released', 'fulfilled')", name: "stock_reservations_status_check"
    add_index :stock_reservations, [ :id, :shop_id ], unique: true
    add_index :stock_reservations, [ :product_inventory_id, :idempotency_key ], unique: true, name: "index_stock_reservations_on_inventory_and_key"
    add_index :stock_reservations, [ :shop_id, :product_id, :status ], name: "index_stock_reservations_on_shop_product_status"

    create_table :stock_movements do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :product, null: false, foreign_key: false
      t.references :product_inventory, null: false, foreign_key: false
      t.references :stock_reservation, foreign_key: false
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.string :movement_type, null: false
      t.decimal :quantity, precision: 12, scale: 3, null: false
      t.decimal :on_hand_delta, precision: 12, scale: 3, null: false, default: 0
      t.string :reason, null: false
      t.timestamps
    end
    add_foreign_key :stock_movements, :products, column: [ :product_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_foreign_key :stock_movements, :product_inventories, column: [ :product_inventory_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_foreign_key :stock_movements, :stock_reservations, column: [ :stock_reservation_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_check_constraint :stock_movements, "movement_type IN ('receipt', 'correction', 'reservation', 'allocation', 'release', 'fulfillment')", name: "stock_movements_type_check"
    add_check_constraint :stock_movements, "quantity > 0", name: "stock_movements_quantity_positive"
    add_check_constraint :stock_movements, "movement_type <> 'receipt' OR on_hand_delta = quantity", name: "stock_movements_receipt_delta"
    add_check_constraint :stock_movements, "movement_type <> 'correction' OR (on_hand_delta <> 0 AND abs(on_hand_delta) = quantity)", name: "stock_movements_correction_delta"
    add_check_constraint :stock_movements, "movement_type NOT IN ('reservation', 'allocation', 'release') OR on_hand_delta = 0", name: "stock_movements_commitment_delta"
    add_check_constraint :stock_movements, "movement_type <> 'fulfillment' OR on_hand_delta = -quantity", name: "stock_movements_fulfillment_delta"
    add_index :stock_movements, [ :shop_id, :product_id, :created_at ], name: "index_stock_movements_on_shop_product_created"
  end
end
