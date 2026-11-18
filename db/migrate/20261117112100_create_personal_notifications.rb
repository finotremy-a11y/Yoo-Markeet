class CreatePersonalNotifications < ActiveRecord::Migration[8.1]
  def change
    create_table :personal_notifications do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.string :kind, null: false
      t.string :source_key, null: false
      t.references :order_notification, foreign_key: { on_delete: :cascade }
      t.references :group_notification, foreign_key: { on_delete: :cascade }
      t.references :message_notification, foreign_key: { on_delete: :cascade }
      t.references :service_notification_event, foreign_key: { on_delete: :cascade }
      t.references :security_event, foreign_key: { on_delete: :cascade }
      t.references :moderation_event, foreign_key: { to_table: :communication_moderation_events, on_delete: :cascade }
      t.datetime :read_at
      t.timestamps
    end
    add_index :personal_notifications, [ :user_id, :source_key ], unique: true
    add_index :personal_notifications, [ :user_id, :created_at, :id ], name: "personal_notifications_inbox"
    add_index :personal_notifications, [ :user_id, :read_at ]
    add_check_constraint :personal_notifications,
      "num_nonnulls(order_notification_id,group_notification_id,message_notification_id,service_notification_event_id,security_event_id,moderation_event_id) = 1",
      name: "personal_notifications_one_source"
    add_check_constraint :personal_notifications, <<~SQL.squish, name: "personal_notifications_source_identity"
      (order_notification_id IS NOT NULL AND source_key = 'order_notification:' || order_notification_id::text AND kind IN ('order','delivery','billing')) OR
      (group_notification_id IS NOT NULL AND source_key = 'group_notification:' || group_notification_id::text AND kind = 'group') OR
      (message_notification_id IS NOT NULL AND source_key = 'message_notification:' || message_notification_id::text AND kind IN ('message','attachment_failure')) OR
      (service_notification_event_id IS NOT NULL AND source_key = 'service_notification_event:' || service_notification_event_id::text AND kind IN ('account','security','stock')) OR
      (security_event_id IS NOT NULL AND source_key = 'security_event:' || security_event_id::text AND kind = 'security') OR
      (moderation_event_id IS NOT NULL AND source_key = 'moderation_event:' || moderation_event_id::text AND kind = 'moderation_decision')
    SQL
  end
end
