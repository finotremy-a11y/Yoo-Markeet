class EnforceStockProductConsistency < ActiveRecord::Migration[8.1]
  def change
    add_index :product_inventories, [ :id, :shop_id, :product_id ], unique: true,
      name: "index_product_inventories_on_id_shop_and_product"

    remove_foreign_key :stock_reservations, column: [ :product_inventory_id, :shop_id ]
    add_foreign_key :stock_reservations, :product_inventories,
      column: [ :product_inventory_id, :shop_id, :product_id ],
      primary_key: [ :id, :shop_id, :product_id ]

    remove_foreign_key :stock_movements, column: [ :product_inventory_id, :shop_id ]
    add_foreign_key :stock_movements, :product_inventories,
      column: [ :product_inventory_id, :shop_id, :product_id ],
      primary_key: [ :id, :shop_id, :product_id ]
  end
end
