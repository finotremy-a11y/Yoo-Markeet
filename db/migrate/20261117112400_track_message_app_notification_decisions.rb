class TrackMessageAppNotificationDecisions < ActiveRecord::Migration[8.1]
  def change
    add_column :message_notifications, :app_status, :string, null: false, default: "pending"
    add_column :message_notifications, :app_decided_at, :datetime
    reversible do |direction|
      direction.up do
        # Historical group messages have no source-time proof of app opt-in.
        execute <<~SQL
          UPDATE message_notifications n
          SET app_status = 'suppressed', app_decided_at = CURRENT_TIMESTAMP
          FROM messages m JOIN conversations c ON c.id = m.conversation_id
          WHERE n.message_id = m.id AND n.kind = 'message' AND c.scope_kind = 'group'
        SQL
        execute <<~SQL
          UPDATE message_notifications n
          SET app_status = 'delivered', app_decided_at = CURRENT_TIMESTAMP
          WHERE n.app_status = 'pending' AND EXISTS (
            SELECT 1 FROM personal_notifications p WHERE p.message_notification_id = n.id
          )
        SQL
      end
    end
    add_index :message_notifications, [ :app_status, :id ], where: "app_status = 'pending'",
      name: "message_notifications_pending_app"
    add_check_constraint :message_notifications,
      "app_status IN ('pending','delivered','suppressed') AND ((app_status = 'pending') = (app_decided_at IS NULL))",
      name: "message_notifications_app_decision"
  end
end
