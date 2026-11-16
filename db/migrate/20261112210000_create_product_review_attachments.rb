class CreateProductReviewAttachments < ActiveRecord::Migration[8.1]
  def change
    create_table :product_review_attachments do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :product_moderation_review, null: false, foreign_key: true, index: { name: "index_review_attachments_on_review" }
      t.string :scan_status, null: false, default: "pending"
      t.string :scan_result
      t.datetime :scanned_at
      t.timestamps
    end
    add_check_constraint :product_review_attachments, "scan_status IN ('pending', 'clean', 'rejected')", name: "review_attachments_scan_status_check"
  end
end
