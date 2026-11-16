class ModerationNotificationDispatchJob < ApplicationJob
  queue_as :default

  def perform
    ActsAsTenant.without_tenant do
      ProductModerationEvent.where(notification_delivered_at: nil).find_each do |event|
        ModerationNotificationJob.perform_later("moderation", event.shop_id, event.id)
      end
      ProductModerationReviewEvent.where(event_type: %w[information_requested decided], notification_delivered_at: nil).find_each do |event|
        ModerationNotificationJob.perform_later("review", event.shop_id, event.id)
      end
      ProductModerationReview.where(acknowledged_at: nil).find_each do |review|
        ModerationNotificationJob.perform_later("receipt", review.shop_id, review.id)
      end
    end
  end
end
