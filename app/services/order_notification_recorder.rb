class OrderNotificationRecorder
  def self.call(event:, kind: event.action)
    raise ArgumentError, "Invalid notification kind" unless OrderNotification::KINDS.include?(kind)

    order = event.order
    expected_action = OrderNotification.source_action_for(kind)
    raise ArgumentError, "Notification source does not match" unless event.action == expected_action

    recipient_id = OrderNotification::SELLER_KINDS.include?(kind) ? order.shop.user_id : order.user_id
    notification = OrderNotification.create_or_find_by!(shop_id: order.shop_id, order_id: order.id, order_event_id: event.id,
      recipient_id: recipient_id, kind: kind)
    call(event: event, kind: "fulfillment_change_confirmed") if kind == "accept_fulfillment_change"
    notification
  end
end
