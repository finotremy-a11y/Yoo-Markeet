class TrackModerationNotifications < ActiveRecord::Migration[8.1]
  def change
    add_column :product_moderation_events, :notification_delivered_at, :datetime
    add_column :product_moderation_review_events, :notification_delivered_at, :datetime
    add_index :product_moderation_events, :notification_delivered_at, where: "notification_delivered_at IS NULL", name: "index_moderation_events_pending_notifications"
    add_index :product_moderation_review_events, :notification_delivered_at, where: "notification_delivered_at IS NULL AND event_type IN ('information_requested', 'decided')", name: "index_review_events_pending_notifications"
  end
end
