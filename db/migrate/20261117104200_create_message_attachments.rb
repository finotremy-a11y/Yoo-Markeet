class CreateMessageAttachments < ActiveRecord::Migration[8.1]
  def change
    create_table :message_attachments do |t|
      t.references :message, null: false, foreign_key: true
      t.references :blob, foreign_key: { to_table: :active_storage_blobs }, index: { unique: true }
      t.integer :position, null: false
      t.string :scan_status, null: false, default: "pending"
      t.datetime :scanned_at
      t.timestamps
    end

    add_index :message_attachments, [ :message_id, :position ], unique: true
    add_check_constraint :message_attachments, "position BETWEEN 1 AND 3", name: "message_attachments_position_check"
    add_check_constraint :message_attachments,
      "scan_status IN ('pending', 'clean', 'rejected')", name: "message_attachments_scan_status_check"
    add_check_constraint :message_attachments,
      "(scan_status = 'rejected') = (blob_id IS NULL)", name: "message_attachments_blob_status_check"
    add_check_constraint :message_attachments,
      "(scan_status = 'pending') = (scanned_at IS NULL)", name: "message_attachments_scan_timestamp_check"
  end
end
