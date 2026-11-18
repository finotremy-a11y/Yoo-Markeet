class GroupNotificationDispatchJob < ApplicationJob
  class DeliveryFailure < StandardError; end

  queue_as :default
  retry_on StandardError, wait: 1.minute, attempts: 5

  def perform(shop_id, notification_id)
    error = nil
    ActsAsTenant.without_tenant do
      reference = GroupNotification.find_by(id: notification_id, shop_id:)
      return unless reference

      GroupNotification.transaction do
        recipient = User.lock("FOR NO KEY UPDATE").find_by(id: reference.recipient_id)
        shop = Shop.lock.find_by(id: shop_id)
        next unless recipient && shop

        ActsAsTenant.with_tenant(shop) do
          notification = GroupNotification.lock.find_by(id: notification_id, recipient_id: recipient.id)
          next unless notification && !notification.email_delivered_at? && !notification.email_suppressed_at?
          next if notification.next_email_attempt_at && notification.next_email_attempt_at > Time.current

          if !recipient.personal_history_access? || recipient.alert_email_addresses.empty?
            notification.update!(email_suppressed_at: Time.current)
            next
          end

          begin
            GroupMailer.notification(notification).deliver_now
            notification.update!(email_delivered_at: Time.current, email_attempts: notification.email_attempts + 1,
              last_email_error: nil, next_email_attempt_at: nil)
          rescue StandardError => exception
            notification.update!(email_attempts: notification.email_attempts + 1,
              last_email_error: exception.class.name.to_s.first(120), next_email_attempt_at: 1.minute.from_now)
            error = DeliveryFailure.new("Group notification delivery failed")
          end
        end
      end
    end
    raise error if error
  end
end
