class AddProductModeration < ActiveRecord::Migration[8.1]
  def change
    add_column :products, :moderation_status, :string, null: false, default: "none"
    add_check_constraint :products, "moderation_status IN ('none', 'correction_requested', 'suspended')", name: "products_moderation_status_check"

    create_table :product_moderation_events do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :product, null: false, foreign_key: true
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.string :measure, null: false
      t.string :category, null: false
      t.text :reason, null: false
      t.text :corrections, null: false
      t.timestamps
    end
    add_index :product_moderation_events, [ :product_id, :created_at ]
  end
end
