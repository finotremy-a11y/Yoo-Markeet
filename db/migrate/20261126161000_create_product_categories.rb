class CreateProductCategories < ActiveRecord::Migration[8.1]
  def change
    create_table :product_categories do |t|
      t.string :name, limit: 200, null: false
      t.datetime :archived_at
      t.timestamps
    end
    add_index :product_categories, "lower(name)", unique: true
    add_index :product_categories, :archived_at
    add_check_constraint :product_categories,
      "name = btrim(name) AND char_length(name) BETWEEN 1 AND 200",
      name: "product_categories_name_check"

    add_reference :products, :product_category, null: true, foreign_key: { on_delete: :restrict }
  end
end
