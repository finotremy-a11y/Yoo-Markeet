class AddSellerExportOutboxAndClaims < ActiveRecord::Migration[8.1]
  def change
    change_column_null :seller_export_render_admissions, :seller_export_render_slot_id, true
    add_column :seller_export_render_admissions, :released_at, :datetime
    remove_index :seller_export_render_admissions, :shop_id
    add_index :seller_export_render_admissions, :shop_id, unique: true, where: "released_at IS NULL"
    add_check_constraint :seller_export_render_admissions,
      "(released_at IS NULL AND seller_export_render_slot_id IS NOT NULL) OR (released_at IS NOT NULL AND seller_export_render_slot_id IS NULL)",
      name: "seller_export_render_admissions_occupancy"
    add_index :seller_export_render_admissions, [ :id, :shop_id ], unique: true
    create_table :seller_export_outboxes do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :seller_export_render_admission, null: false, index: { unique: true }
      t.datetime :dispatch_after, null: false
      t.datetime :last_enqueued_at
      t.timestamps
      t.index :dispatch_after
    end
    add_foreign_key :seller_export_outboxes, :seller_export_render_admissions,
      column: [ :seller_export_render_admission_id, :shop_id ], primary_key: [ :id, :shop_id ]

    create_table :seller_export_render_claims do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :seller_export_render_admission, null: false, index: { unique: true }
      t.uuid :owner_token, null: false, index: { unique: true }
      t.uuid :fencing_token, null: false
      t.datetime :captured_at
      t.datetime :published_at
      t.datetime :failed_at
      t.string :failure_class
      t.references :blob, foreign_key: { to_table: :active_storage_blobs, on_delete: :nullify }
      t.string :staged_blob_key
      t.bigint :published_export_id
      t.timestamps
      t.check_constraint "NOT (published_at IS NOT NULL AND failed_at IS NOT NULL)",
        name: "seller_export_render_claims_terminal"
      t.check_constraint "published_at IS NULL OR (captured_at IS NOT NULL AND published_export_id IS NOT NULL)",
        name: "seller_export_render_claims_publication"
    end
    add_foreign_key :seller_export_render_claims, :seller_export_render_admissions,
      column: [ :seller_export_render_admission_id, :shop_id ], primary_key: [ :id, :shop_id ]

    add_column :seller_order_exports, :snapshot_at, :datetime
    add_column :seller_professional_customer_exports, :snapshot_at, :datetime
  end
end
