class CreateProductReports < ActiveRecord::Migration[8.1]
  def change
    create_table :product_reports do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :product, null: false, foreign_key: true
      t.references :reporter, foreign_key: { to_table: :users }
      t.string :category, null: false
      t.text :reason, null: false
      t.datetime :closed_at
      t.timestamps
    end
    add_index :product_reports, [ :closed_at, :created_at ]
  end
end
