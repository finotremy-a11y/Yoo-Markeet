class AddKindToMessageNotifications < ActiveRecord::Migration[8.1]
  def change
    add_column :message_notifications, :kind, :string, null: false, default: "message"
    add_check_constraint :message_notifications, "kind IN ('message','attachment_failure')",
      name: "message_notifications_kind_check"
  end
end
