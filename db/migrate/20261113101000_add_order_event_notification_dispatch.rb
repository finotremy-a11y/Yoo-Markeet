class AddOrderEventNotificationDispatch < ActiveRecord::Migration[8.1]
  def change
    add_column :order_events, :notification_recorded_at, :datetime
    add_index :order_events, [ :created_at, :id ], where: "notification_recorded_at IS NULL",
      name: "index_order_events_pending_notifications"
  end
end
