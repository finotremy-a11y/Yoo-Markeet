module PersonalNotificationsHelper
  def personal_notification_title(notification)
    source = notification.source
    if source.is_a?(OrderNotification)
      t("order_notifications.#{source.kind}.subject")
    elsif source.is_a?(ServiceNotificationEvent)
      t("personal_notifications.events.#{source.kind}")
    else
      t("personal_notifications.kinds.#{notification.kind}")
    end
  end

  def personal_notification_destination(notification)
    source = notification.source
    case source
    when OrderNotification
      OrderNotification::SELLER_KINDS.include?(source.kind) ? seller_order_path(source.order_id) : order_path(source.order_id)
    when MessageNotification
      conversation_path(source.message.conversation_id) if @readable_notification_message_ids&.include?(source.message_id)
    when ServiceNotificationEvent, SecurityEvent
      account_path
    when CommunicationRecipient
      communication_path(source.communication_id)
    when CommunicationModerationEvent
      moderation_review_path(source)
    end
  end
end
