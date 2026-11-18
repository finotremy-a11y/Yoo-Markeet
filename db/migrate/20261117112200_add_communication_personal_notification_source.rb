class AddCommunicationPersonalNotificationSource < ActiveRecord::Migration[8.1]
  def up
    add_reference :personal_notifications, :communication_recipient, foreign_key: { on_delete: :cascade }
    remove_check_constraint :personal_notifications, name: "personal_notifications_one_source"
    add_check_constraint :personal_notifications,
      "num_nonnulls(order_notification_id,group_notification_id,message_notification_id,service_notification_event_id,security_event_id,moderation_event_id,communication_recipient_id) = 1",
      name: "personal_notifications_one_source"
    remove_check_constraint :personal_notifications, name: "personal_notifications_source_identity"
    add_check_constraint :personal_notifications, source_constraint, name: "personal_notifications_source_identity"
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end

  private
    def source_constraint
      <<~SQL.squish
        (order_notification_id IS NOT NULL AND source_key = 'order_notification:' || order_notification_id::text AND kind IN ('order','delivery','billing')) OR
        (group_notification_id IS NOT NULL AND source_key = 'group_notification:' || group_notification_id::text AND kind = 'group') OR
        (message_notification_id IS NOT NULL AND source_key = 'message_notification:' || message_notification_id::text AND kind IN ('message','attachment_failure')) OR
        (service_notification_event_id IS NOT NULL AND source_key = 'service_notification_event:' || service_notification_event_id::text AND kind IN ('account','security','stock')) OR
        (security_event_id IS NOT NULL AND source_key = 'security_event:' || security_event_id::text AND kind = 'security') OR
        (moderation_event_id IS NOT NULL AND source_key = 'moderation_event:' || moderation_event_id::text AND kind = 'moderation_decision') OR
        (communication_recipient_id IS NOT NULL AND source_key = 'communication_recipient:' || communication_recipient_id::text AND kind = 'communication')
      SQL
    end
end
