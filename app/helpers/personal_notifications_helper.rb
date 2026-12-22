module PersonalNotificationsHelper
  def billing_delivery_status(delivery)
    status = delivery.status
    status = "local_simulated_accepted" if status == "simulated_accepted" && delivery.billing_local_simulation
    t("personal_notifications.billing_delivery_status.#{status}")
  end

  def personal_notification_title(notification)
    source = notification.source
    if source.is_a?(OrderNotification)
      t("order_notifications.#{source.kind}.subject")
    elsif source.is_a?(ServiceNotificationEvent) && source.kind == "billing_incident"
      t("personal_notifications.billing_incidents.#{source.billing_incident.kind}")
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
    when ServiceNotificationEvent
      account_path unless source.kind == "billing_incident"
    when SecurityEvent
      account_path
    when CommunicationRecipient
      communication_path(source.communication_id)
    when CommunicationModerationEvent
      moderation_review_path(source)
    end
  end
end
