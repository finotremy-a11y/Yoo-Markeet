class CreateCartsAndCartItems < ActiveRecord::Migration[8.1]
  def change
    create_table :carts do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :user, null: false, foreign_key: true
      t.timestamps
    end
    add_index :carts, [ :shop_id, :user_id ], unique: true
    add_index :carts, [ :id, :shop_id ], unique: true

    create_table :cart_items do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :cart, null: false
      t.references :product, null: false
      t.decimal :quantity, null: false
      t.timestamps
    end
    add_index :cart_items, [ :cart_id, :product_id ], unique: true
    add_foreign_key :cart_items, :carts, column: [ :cart_id, :shop_id ],
      primary_key: [ :id, :shop_id ], on_delete: :cascade
    add_foreign_key :cart_items, :products, column: [ :product_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_check_constraint :cart_items,
      "quantity > 0 AND quantity <= 999999999.999 AND quantity = trunc(quantity, 3) AND quantity <> 'NaN'::numeric",
      name: "cart_items_quantity_check"
  end
end
