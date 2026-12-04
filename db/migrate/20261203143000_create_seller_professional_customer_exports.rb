class CreateSellerProfessionalCustomerExports < ActiveRecord::Migration[8.1]
  def change
    create_table :seller_professional_customer_exports do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :user, null: false, foreign_key: true
      t.references :session, foreign_key: { on_delete: :nullify }
      t.bigint :shop_context_version, null: false
      t.bigint :membership_id
      t.bigint :professional_customers_permission_id
      t.bigint :exports_permission_id
      t.integer :source_count, null: false
      t.datetime :expires_at, null: false
      t.datetime :invalidated_at
      t.datetime :ready_at
      t.timestamps
    end
    add_index :seller_professional_customer_exports, [ :id, :shop_id ], unique: true,
      name: "index_seller_pro_customer_exports_identity"
    add_index :seller_professional_customer_exports, :expires_at, name: "index_seller_pro_customer_exports_expiry"
    add_index :seller_professional_customer_exports, :invalidated_at, where: "invalidated_at IS NOT NULL",
      name: "index_seller_pro_customer_exports_invalidated"
    add_check_constraint :seller_professional_customer_exports, "shop_context_version >= 0 AND source_count >= 0",
      name: "seller_pro_customer_exports_counts_check"

    create_table :seller_professional_customer_export_items do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :seller_professional_customer_export_id, null: false
      t.bigint :professional_customer_id, null: false
      t.datetime :source_updated_at, null: false
      t.timestamps
    end
    add_index :seller_professional_customer_export_items,
      [ :seller_professional_customer_export_id, :professional_customer_id ], unique: true,
      name: "index_seller_pro_customer_export_items_identity"
    add_index :seller_professional_customer_export_items, :professional_customer_id,
      name: "index_seller_pro_customer_export_items_customer"
    add_foreign_key :seller_professional_customer_export_items, :professional_customers,
      column: [ :professional_customer_id, :shop_id ], primary_key: [ :id, :shop_id ], on_delete: :cascade
    add_foreign_key :seller_professional_customer_export_items, :seller_professional_customer_exports,
      column: [ :seller_professional_customer_export_id, :shop_id ], primary_key: [ :id, :shop_id ], on_delete: :cascade

    create_table :seller_professional_customer_export_events do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :actor, null: false, foreign_key: { to_table: :users, on_delete: :restrict }
      t.string :kind, null: false
      t.datetime :created_at, null: false
    end
    add_index :seller_professional_customer_export_events, [ :shop_id, :created_at, :id ],
      name: "index_seller_pro_customer_export_events_history"
    add_check_constraint :seller_professional_customer_export_events, "kind = 'professional_customers_csv'",
      name: "seller_pro_customer_export_events_kind_check"
  end
end
