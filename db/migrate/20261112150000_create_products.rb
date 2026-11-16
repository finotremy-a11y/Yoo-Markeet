class CreateProducts < ActiveRecord::Migration[8.1]
  def change
    create_table :products do |t|
      t.references :shop, null: false, foreign_key: true
      t.string :name, null: false
      t.text :description
      t.string :category
      t.string :origin
      t.string :unit
      t.boolean :available, null: false, default: true
      t.boolean :published, null: false, default: false
      t.timestamps
    end
    add_index :products, [ :shop_id, :published ]
  end
end
