class ModerationNotificationJob < ApplicationJob
  queue_as :default
  retry_on StandardError, wait: 1.minute, attempts: 5

  def perform(kind, shop_id, record_id)
    shop = Shop.find_by(id: shop_id)
    return unless shop

    ActsAsTenant.with_tenant(shop) do
      case kind
      when "moderation"
        deliver_moderation(record_id)
      when "review"
        deliver_review(record_id)
      when "receipt"
        deliver_receipt(record_id)
      else
        raise ArgumentError, "Unknown moderation notification kind"
      end
    end
  end

  private
    def deliver_moderation(id)
      event = ProductModerationEvent.find_by(id: id)
      return unless event

      event.product.with_lock do
        event.lock!
        return if event.notification_delivered_at?

        ProductModerationMailer.decision(event.id).deliver_now
        event.update!(notification_delivered_at: Time.current)
      end
    end

    def deliver_review(id)
      event = ProductModerationReviewEvent.find_by(id: id)
      return unless event
      raise ArgumentError, "Unsupported review notification" unless %w[information_requested decided].include?(event.event_type)

      event.product_moderation_review.product.with_lock do
        event.reload
        return if event.notification_delivered_at?

        ProductModerationReviewMailer.update(event.product_moderation_review_id, event.id).deliver_now
        ProductModerationReviewEvent.where(id: event.id, notification_delivered_at: nil).update_all(notification_delivered_at: Time.current)
      end
    end

    def deliver_receipt(id)
      review = ProductModerationReview.find_by(id: id)
      return unless review

      review.product.with_lock do
        review.reload
        return if review.acknowledged_at?

        ProductModerationReviewMailer.receipt(review.id).deliver_now
      end
    end
end
