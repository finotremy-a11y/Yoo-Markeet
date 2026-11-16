class CreateFulfillmentPointsAndSlots < ActiveRecord::Migration[8.1]
  def change
    create_table :fulfillment_points do |t|
      t.references :shop, null: false, foreign_key: true
      t.string :mode, null: false
      t.string :name, null: false
      t.text :location, null: false
      t.boolean :active, null: false, default: true
      t.integer :fee_cents, null: false, default: 0
      t.timestamps
    end
    add_index :fulfillment_points, [ :id, :shop_id ], unique: true
    add_index :fulfillment_points, [ :shop_id, :active ]
    add_check_constraint :fulfillment_points, "mode IN ('pickup', 'delivery')", name: "fulfillment_points_mode_check"
    add_check_constraint :fulfillment_points, "fee_cents >= 0", name: "fulfillment_points_fee_nonnegative"

    create_table :fulfillment_slots do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :fulfillment_point, null: false, index: true
      t.datetime :starts_at, null: false
      t.datetime :ends_at, null: false
      t.datetime :closes_at, null: false
      t.integer :capacity, null: false
      t.boolean :active, null: false, default: true
      t.timestamps
    end
    add_index :fulfillment_slots, [ :id, :shop_id ], unique: true
    add_index :fulfillment_slots, [ :shop_id, :fulfillment_point_id, :active, :closes_at ], name: "index_fulfillment_slots_on_availability"
    add_foreign_key :fulfillment_slots, :fulfillment_points,
      column: [ :fulfillment_point_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_check_constraint :fulfillment_slots, "capacity > 0", name: "fulfillment_slots_capacity_positive"
    add_check_constraint :fulfillment_slots, "starts_at < ends_at",
      name: "fulfillment_slots_times_check"
  end
end
