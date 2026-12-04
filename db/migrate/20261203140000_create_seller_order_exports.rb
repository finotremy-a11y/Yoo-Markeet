class CreateSellerOrderExports < ActiveRecord::Migration[8.1]
  def change
    add_index :orders, [ :shop_id, :created_at, :id ], name: "index_orders_on_shop_and_created_at"

    create_table :seller_order_exports do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :user, null: false, foreign_key: true
      t.references :session, foreign_key: { on_delete: :nullify }
      t.bigint :shop_context_version, null: false
      t.bigint :membership_id
      t.bigint :orders_permission_id
      t.bigint :exports_permission_id
      t.integer :source_count, null: false
      t.datetime :expires_at, null: false
      t.datetime :invalidated_at
      t.timestamps
    end
    add_index :seller_order_exports, [ :id, :shop_id ], unique: true
    add_index :seller_order_exports, :expires_at
    add_index :seller_order_exports, :invalidated_at, where: "invalidated_at IS NOT NULL"
    add_check_constraint :seller_order_exports, "shop_context_version >= 0 AND source_count >= 0",
      name: "seller_order_exports_counts_check"

    create_table :seller_order_export_items do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :seller_order_export_id, null: false
      t.bigint :order_id, null: false
      # insert_all fills these by default; callers disabling timestamps must supply both.
      t.timestamps
    end
    add_index :seller_order_export_items, [ :seller_order_export_id, :order_id ], unique: true,
      name: "index_seller_order_export_items_on_export_and_order"
    add_index :seller_order_export_items, :order_id
    add_foreign_key :seller_order_export_items, :orders,
      column: [ :order_id, :shop_id ], primary_key: [ :id, :shop_id ], on_delete: :cascade
    add_foreign_key :seller_order_export_items, :seller_order_exports,
      column: [ :seller_order_export_id, :shop_id ], primary_key: [ :id, :shop_id ], on_delete: :cascade

    create_table :seller_order_export_events do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :actor, null: false, foreign_key: { to_table: :users, on_delete: :restrict }
      t.string :kind, null: false
      t.datetime :created_at, null: false
    end
    add_index :seller_order_export_events, [ :shop_id, :created_at, :id ],
      name: "index_seller_order_export_events_for_history"
    add_check_constraint :seller_order_export_events, "kind = 'orders_csv'",
      name: "seller_order_export_events_kind_check"
  end
end
