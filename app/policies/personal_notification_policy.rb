class PersonalNotificationPolicy < ApplicationPolicy
  def update?
    record.readable_by?(user)
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless user && user.account_closed_at.nil?

      own = scope.where(user_id: user.id)
      readable_messages = MessagePolicy::Scope.new(user, Message.all).resolve.select(:id)
      legacy_failures = MessageNotification.where(kind: "attachment_failure",
        message_id: Message.where(shop_sender_first_name: nil).select(:id))
      message_notices = MessageNotification.where(message_id: readable_messages)
        .or(legacy_failures).where(app_status: "delivered").select(:id)
      readable = own.where(message_notification_id: nil).or(own.where(message_notification_id: message_notices))
      communications = CommunicationPolicy::Scope.new(user, Communication.all).resolve.select(:id)
      recipients = CommunicationRecipient.where(communication_id: communications, user_id: user.id,
        channel: "app", status: %w[sent unknown]).select(:id)
      readable = readable.where(communication_recipient_id: nil).or(readable.where(communication_recipient_id: recipients))
      invalid_billing = ServiceNotificationEvent.where(kind: "billing_incident")
      if BillingFeature.enabled? && user.active? && user.seller?
        owned_shops = Shop.where(user_id: user.id, closed_at: nil).select(:id)
        invalid_billing = invalid_billing.where.not(shop_id: owned_shops)
      end
      readable.where.not(service_notification_event_id: invalid_billing.select(:id))
        .or(readable.where(service_notification_event_id: nil))
    end
  end
end
