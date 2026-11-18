class CreateModerationNotices < ActiveRecord::Migration[8.1]
  def change
    create_table :moderation_notices do |t|
      t.references :communication_moderation_event, null: false, foreign_key: true, index: { name: "moderation_notices_event" }
      t.references :recipient, null: false, foreign_key: { to_table: :users }
      t.string :status, null: false, default: "pending"
      t.integer :attempts, null: false, default: 0
      t.datetime :attempted_at
      t.datetime :sent_at
      t.string :last_error_code
      t.timestamps
    end
    add_index :moderation_notices, [ :communication_moderation_event_id, :recipient_id ],
      unique: true, name: "moderation_notices_source_recipient"
    add_index :moderation_notices, [ :status, :id ]
    add_check_constraint :moderation_notices, "status IN ('pending', 'sending', 'sent', 'failed', 'suppressed', 'unknown')",
      name: "moderation_notices_status_check"
    add_check_constraint :moderation_notices, "attempts >= 0", name: "moderation_notices_attempts_check"
  end
end
