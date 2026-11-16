class CreateShopDiscoveryInteractions < ActiveRecord::Migration[8.1]
  def change
    create_table :product_favorites do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :product, null: false, foreign_key: true
      t.references :user, null: false, foreign_key: true
      t.timestamps
    end
    add_index :product_favorites, [ :user_id, :product_id ], unique: true

    create_table :shop_follows do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :user, null: false, foreign_key: true
      t.timestamps
    end
    add_index :shop_follows, [ :user_id, :shop_id ], unique: true

    create_table :shop_posts do |t|
      t.references :shop, null: false, foreign_key: true
      t.text :body, null: false
      t.timestamps
    end
    add_index :shop_posts, [ :shop_id, :created_at ]
  end
end
