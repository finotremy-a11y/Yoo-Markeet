class CreateMessageNotifications < ActiveRecord::Migration[8.1]
  def change
    create_table :message_notifications do |t|
      t.references :message, null: false, foreign_key: { on_delete: :cascade }
      t.references :recipient, null: false, foreign_key: { to_table: :users }
      t.string :status, null: false, default: "pending"
      t.integer :attempts, null: false, default: 0
      t.datetime :email_delivered_at
      t.datetime :next_attempt_at
      t.string :last_error_code
      t.datetime :read_at
      t.timestamps
    end
    add_index :message_notifications, [ :message_id, :recipient_id ], unique: true
    add_index :message_notifications, [ :status, :next_attempt_at, :id ]
    add_check_constraint :message_notifications, "status IN ('pending','sent','failed','suppressed','unknown') AND attempts >= 0",
      name: "message_notifications_status_check"
  end
end
