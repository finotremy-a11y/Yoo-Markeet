class CreateShopMedia < ActiveRecord::Migration[8.1]
  def change
    add_index :products, [ :id, :shop_id ], unique: true

    create_table :shop_media do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :product, foreign_key: false
      t.references :blob, foreign_key: { to_table: :active_storage_blobs }, index: { unique: true }
      t.string :kind, null: false
      t.string :scan_status, null: false, default: "pending"
      t.string :scan_result
      t.datetime :scanned_at
      t.timestamps
    end
    add_foreign_key :shop_media, :products, column: [ :product_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_check_constraint :shop_media, "kind IN ('logo', 'shop_photo', 'product_image')", name: "shop_media_kind"
    add_check_constraint :shop_media, "(kind = 'product_image') = (product_id IS NOT NULL)", name: "shop_media_product_kind"
    add_check_constraint :shop_media, "scan_status IN ('pending', 'clean', 'rejected')", name: "shop_media_scan_status"
    add_check_constraint :shop_media, "(scan_status = 'rejected') = (blob_id IS NULL)", name: "shop_media_blob_status"
    add_index :shop_media, :shop_id, unique: true, where: "kind = 'logo' AND scan_status <> 'rejected'", name: "index_shop_media_on_active_logo"
    add_index :shop_media, [ :shop_id, :kind, :product_id, :scan_status ], name: "index_shop_media_on_limits"
  end
end
