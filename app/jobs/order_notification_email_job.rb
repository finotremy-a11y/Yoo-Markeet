class OrderNotificationEmailJob < ApplicationJob
  class DeliveryFailure < StandardError; end

  queue_as :default
  retry_on StandardError, wait: 1.minute, attempts: 5

  def perform(shop_id, notification_id)
    error = nil
    ActsAsTenant.without_tenant do
      reference = OrderNotification.find_by(id: notification_id, shop_id: shop_id)
      return unless reference

      OrderNotification.transaction do
        recipient = User.lock("FOR NO KEY UPDATE").find_by(id: reference.recipient_id)
        shop = Shop.lock.find_by(id: shop_id)
        next unless recipient && shop

        ActsAsTenant.with_tenant(shop) do
          order = Order.lock.find_by(id: reference.order_id)
          notification = OrderNotification.lock.find_by(id: notification_id, order_id: order&.id)
          next unless order && notification && !notification.email_delivered_at? && !notification.email_suppressed_at?
          next if notification.next_email_attempt_at && notification.next_email_attempt_at > Time.current

          expected = OrderNotification::SELLER_KINDS.include?(notification.kind) ? shop.user_id : order.user_id
          if recipient.id != expected || !notification.valid? || !recipient.personal_history_access? || stale?(notification, order)
            notification.update!(email_suppressed_at: Time.current, last_email_error: nil)
            next
          end
          deadline = due_at(notification, order)
          if deadline && Time.current < deadline
            notification.update!(next_email_attempt_at: deadline)
            next
          end
          addresses = recipient.alert_email_addresses
          if addresses.empty?
            notification.update!(next_email_attempt_at: 1.hour.from_now, last_email_error: "NoVerifiedAddress")
            next
          end
          begin
            OrderNotificationMailer.notice(notification, addresses).deliver_now
            notification.update!(email_delivered_at: Time.current, email_attempts: notification.email_attempts + 1,
              last_email_error: nil, next_email_attempt_at: nil)
          rescue StandardError => exception
            notification.update!(email_attempts: notification.email_attempts + 1,
              last_email_error: exception.class.name.to_s.first(120), next_email_attempt_at: 1.minute.from_now)
            error = DeliveryFailure.new("Order notification delivery failed")
          end
        end
      end
    end
    raise error if error
  end

  private
    def due_at(notification, order)
      case notification.kind
      when "order_reminder_24" then order.created_at + 24.hours
      when "order_unanswered_48" then order.created_at + 48.hours
      when "cancellation_reminder_24" then notification.order_event.order_cancellation_request.created_at + 24.hours
      when "cancellation_unanswered_48" then notification.order_event.order_cancellation_request.created_at + 48.hours
      end
    end

    def stale?(notification, order)
      case notification.kind
      when "propose_group_delivery"
        id = notification.order_event.operation["group_delivery_proposal_id"]
        !GroupDeliveryProposal.exists?(id: id, shop_id: notification.shop_id, status: "pending")
      when "propose_fulfillment_change"
        notification.order_event.order_fulfillment_proposal&.status != "pending"
      when "submit", "order_reminder_24", "order_unanswered_48"
        order.status != "submitted"
      when "request_cancellation", "cancellation_reminder_24", "cancellation_unanswered_48"
        request = notification.order_event.order_cancellation_request
        !request || request.status != "pending"
      else
        false
      end
    end
end
