class AddCodeToProducts < ActiveRecord::Migration[8.1]
  def change
    add_column :products, :code, :string, limit: 100, collation: "C"
    add_index :products, [ :shop_id, :code ], unique: true, where: "code IS NOT NULL",
      name: "index_products_on_shop_id_and_code"
    add_check_constraint :products,
      "code IS NULL OR (code ~ '^[A-Za-z0-9]' AND code !~ '[^A-Za-z0-9._/-]')",
      name: "products_code_format_check"
  end
end
