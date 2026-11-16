class LinkReviewAttachmentsToBlobs < ActiveRecord::Migration[8.1]
  def change
    add_reference :product_review_attachments, :blob, foreign_key: { to_table: :active_storage_blobs }, index: { unique: true }
    add_check_constraint :product_review_attachments, "(scan_status = 'rejected') = (blob_id IS NULL)", name: "review_attachments_blob_status_check"
  end
end
