class OrderNotificationEmailJob < ApplicationJob
  queue_as :default

  def perform(shop_id, notification_id)
    ActsAsTenant.without_tenant do
      reference = OrderNotification.find_by(id: notification_id, shop_id: shop_id)
      return unless reference
      attempt = NotificationEmailAttempt.claim_scheduled(reference)
      return unless attempt

      OrderNotification.transaction do
        recipient = User.lock("FOR NO KEY UPDATE").find_by(id: reference.recipient_id)
        shop = Shop.lock.find_by(id: shop_id)
        next unless recipient && shop

        ActsAsTenant.with_tenant(shop) do
          order = Order.lock.find_by(id: reference.order_id)
          notification = OrderNotification.lock.find_by(id: notification_id, order_id: order&.id)
          next unless order && NotificationEmailAttempt.current?(notification, attempt, status: :email_status, attempts: :email_attempts)

          expected = OrderNotification::SELLER_KINDS.include?(notification.kind) ? shop.user_id : order.user_id
          if recipient.id != expected || !notification.valid? || !recipient.personal_history_access? || stale?(notification, order)
            notification.update!(email_status: "suppressed", email_suppressed_at: Time.current, last_email_error: nil)
            next
          end
          deadline = due_at(notification, order)
          if deadline && Time.current < deadline
            defer(notification, deadline)
            next
          end
          addresses = recipient.alert_email_addresses
          if addresses.empty?
            defer(notification, 1.hour.from_now, error_code: "NoVerifiedAddress")
            next
          end
          NotificationEmailAttempt.deliver_scheduled(notification) do
            OrderNotificationMailer.notice(notification, addresses).deliver_now
          end
        end
      end
    end
  end

  private
    def defer(notification, at, error_code: nil)
      notification.update!(email_status: "pending", email_attempts: notification.email_attempts - 1,
        next_email_attempt_at: at, last_email_error: error_code)
    end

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
