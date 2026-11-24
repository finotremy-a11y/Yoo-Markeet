class MessageNotificationEmailJob < ApplicationJob
  queue_as :default

  def perform(notification_id)
    ActsAsTenant.without_tenant do
      reference = MessageNotification.find_by(id: notification_id)
      return unless reference

      attempt = NotificationEmailAttempt.claim(reference)
      return unless attempt

      MessageNotification.transaction do
        recipient = User.lock("FOR NO KEY UPDATE").find(reference.recipient_id)
        conversation = reference.message.conversation
        MessageWorkflow.lock_context!(conversation)
        notification = MessageNotification.lock.find_by(id: notification_id)
        return unless NotificationEmailAttempt.current?(notification, attempt)

        category = conversation.scope_kind == "group" ? "group_announcements" : "direct_messages"
        allowed = if notification.attachment_failure?
          notification.message.author_id == recipient.id && notification.message.status == "awaiting_text_confirmation" &&
            (notification.message.shop_sender_first_name.nil? ||
              ConversationPolicy.new(recipient, conversation).staff_shop_access?)
        else
          author = notification.message.author
          sender_allowed = author.active? || author.moderation_review_conversation?(conversation)
          group_allowed = conversation.scope_kind != "group" || conversation.group.active?
          notification.message.status == "published" && sender_allowed && group_allowed &&
            MessagePolicy.new(recipient, notification.message).show? &&
            NotificationPreferences.enabled?(user: recipient, category:, channel: "email")
        end
        unless recipient.active? && allowed
          notification.update!(status: "suppressed")
          return
        end
        if recipient.alert_email_addresses.empty?
          notification.update!(status: "failed", last_error_code: "NoVerifiedAddress")
          return
        end
        NotificationEmailAttempt.deliver(notification, sent: { email_delivered_at: Time.current }) do
          if notification.attachment_failure?
            MessageAttachmentFailureMailer.failure(notification.message_id).deliver_now
          else
            MessageMailer.notice(notification, recipient.alert_email_addresses).deliver_now
          end
        end
      end
    end
  end
end
