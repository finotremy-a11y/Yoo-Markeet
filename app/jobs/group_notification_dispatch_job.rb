class GroupNotificationDispatchJob < ApplicationJob
  queue_as :default

  def perform(shop_id, notification_id)
    ActsAsTenant.without_tenant do
      reference = GroupNotification.find_by(id: notification_id, shop_id:)
      return unless reference
      attempt = NotificationEmailAttempt.claim_scheduled(reference)
      return unless attempt

      GroupNotification.transaction do
        recipient = User.lock("FOR NO KEY UPDATE").find_by(id: reference.recipient_id)
        shop = Shop.lock.find_by(id: shop_id)
        next unless recipient && shop

        ActsAsTenant.with_tenant(shop) do
          notification = GroupNotification.lock.find_by(id: notification_id, recipient_id: recipient.id)
          next unless NotificationEmailAttempt.current?(notification, attempt, status: :email_status, attempts: :email_attempts)

          if !recipient.personal_history_access? || recipient.alert_email_addresses.empty?
            notification.update!(email_status: "suppressed", email_suppressed_at: Time.current)
            next
          end

          NotificationEmailAttempt.deliver_scheduled(notification) do
            GroupMailer.notification(notification).deliver_now
          end
        end
      end
    end
  end
end
