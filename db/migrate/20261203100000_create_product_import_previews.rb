class CreateProductImportPreviews < ActiveRecord::Migration[8.1]
  def change
    create_table :product_import_previews do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :user, null: false, foreign_key: true
      t.references :session, null: false, foreign_key: { on_delete: :cascade }
      t.string :token_digest, null: false
      t.string :state, null: false, default: "pending"
      t.text :payload
      t.integer :visited_pages, null: false, default: 0
      t.integer :page_count, null: false
      t.datetime :expires_at, null: false
      t.datetime :receipt_expires_at
      t.integer :created_count
      t.integer :updated_count
      t.timestamps
    end

    add_index :product_import_previews, :token_digest, unique: true
    add_index :product_import_previews, :expires_at, where: "state = 'pending'",
      name: "index_product_import_previews_pending_expiration"
    add_index :product_import_previews, :receipt_expires_at, where: "state = 'confirmed'",
      name: "index_product_import_previews_receipt_expiration"

    add_check_constraint :product_import_previews, "char_length(btrim(token_digest)) > 0",
      name: "product_import_previews_token_present"
    add_check_constraint :product_import_previews, "visited_pages >= 0 AND page_count > 0",
      name: "product_import_previews_pages_valid"
    add_check_constraint :product_import_previews, <<~SQL.squish, name: "product_import_previews_state_consistent"
      (state = 'pending' AND payload IS NOT NULL AND receipt_expires_at IS NULL
        AND created_count IS NULL AND updated_count IS NULL) OR
      (state = 'confirmed' AND payload IS NULL AND receipt_expires_at IS NOT NULL
        AND created_count IS NOT NULL AND created_count >= 0
        AND updated_count IS NOT NULL AND updated_count >= 0)
    SQL
  end
end
