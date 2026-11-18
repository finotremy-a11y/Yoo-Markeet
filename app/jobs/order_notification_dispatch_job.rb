class OrderNotificationDispatchJob < ApplicationJob
  queue_as :default

  def perform(at: Time.current)
    ActsAsTenant.without_tenant do
      NotificationEmailAttempt.recover_scheduled(OrderNotification.all)
      OrderEvent.where(notification_recorded_at: nil, action: OrderNotification::EVENT_KINDS).find_each do |event|
        record_event(event.shop_id, event.order_id, event.id)
      end
      pending_order_reminders(at).find_each do |order|
        record_order_reminders(order.shop_id, order.id, at)
      end
      pending_cancellation_reminders(at).find_each do |request|
        record_cancellation_reminders(request.shop_id, request.order_id, request.id, at)
      end
      OrderNotification.pending_email(at).find_each do |notification|
        OrderNotificationEmailJob.perform_later(notification.shop_id, notification.id)
      end
    end
  end

  private
    def pending_order_reminders(at)
      Order.where(status: "submitted").where("orders.created_at <= ?", at - 24.hours).where(<<~SQL, at - 48.hours)
        EXISTS (
          SELECT 1 FROM order_events e
          WHERE e.order_id = orders.id AND e.shop_id = orders.shop_id AND e.action = 'submit'
          AND (
            NOT EXISTS (SELECT 1 FROM order_notifications n WHERE n.order_event_id = e.id AND n.kind = 'order_reminder_24')
            OR (orders.created_at <= ? AND NOT EXISTS
              (SELECT 1 FROM order_notifications n WHERE n.order_event_id = e.id AND n.kind = 'order_unanswered_48'))
          )
        )
      SQL
    end

    def pending_cancellation_reminders(at)
      OrderCancellationRequest.where(status: "pending")
        .where("order_cancellation_requests.created_at <= ?", at - 24.hours)
        .where(<<~SQL, at - 48.hours)
          EXISTS (
            SELECT 1 FROM order_events e
            WHERE e.order_cancellation_request_id = order_cancellation_requests.id
              AND e.shop_id = order_cancellation_requests.shop_id AND e.action = 'request_cancellation'
            AND (
              NOT EXISTS (SELECT 1 FROM order_notifications n WHERE n.order_event_id = e.id AND n.kind = 'cancellation_reminder_24')
              OR (order_cancellation_requests.created_at <= ? AND NOT EXISTS
                (SELECT 1 FROM order_notifications n WHERE n.order_event_id = e.id AND n.kind = 'cancellation_unanswered_48'))
            )
          )
        SQL
    end

    def record_event(shop_id, order_id, event_id)
      with_locked_order(shop_id, order_id) do |order|
        event = order.order_events.lock.find_by(id: event_id, notification_recorded_at: nil)
        next unless event && OrderNotification::EVENT_KINDS.include?(event.action)

        stale = (event.action == "submit" && order.status != "submitted") ||
          (event.action == "request_cancellation" && event.order_cancellation_request&.status != "pending")
        OrderNotificationRecorder.call(event: event) unless stale
        OrderEvent.where(id: event.id, notification_recorded_at: nil).update_all(notification_recorded_at: Time.current)
      end
    end

    def record_order_reminders(shop_id, order_id, at)
      with_locked_order(shop_id, order_id) do |order|
        next unless order.status == "submitted" && order.created_at <= at - 24.hours

        event = order.order_events.find_by(action: "submit")
        next unless event

        OrderNotificationRecorder.call(event: event, kind: "order_reminder_24")
        OrderNotificationRecorder.call(event: event, kind: "order_unanswered_48") if order.created_at <= at - 48.hours
      end
    end

    def record_cancellation_reminders(shop_id, order_id, request_id, at)
      with_locked_order(shop_id, order_id) do |order|
        request = order.order_cancellation_requests.lock.find_by(id: request_id, status: "pending")
        next unless request && request.created_at <= at - 24.hours

        event = order.order_events.find_by(action: "request_cancellation", order_cancellation_request_id: request.id)
        next unless event

        OrderNotificationRecorder.call(event: event, kind: "cancellation_reminder_24")
        if request.created_at <= at - 48.hours
          OrderNotificationRecorder.call(event: event, kind: "cancellation_unanswered_48")
        end
      end
    end

    def with_locked_order(shop_id, order_id)
      shop_owner_id = Shop.where(id: shop_id).pick(:user_id)
      buyer_id = Order.where(id: order_id, shop_id: shop_id).pick(:user_id)
      return unless shop_owner_id && buyer_id

      Order.transaction(requires_new: true) do
        users = User.where(id: [ shop_owner_id, buyer_id ]).order(:id).lock("FOR NO KEY UPDATE").pluck(:id)
        next unless users.sort == [ shop_owner_id, buyer_id ].uniq.sort

        shop = Shop.lock.find_by(id: shop_id, user_id: shop_owner_id)
        next unless shop

        ActsAsTenant.with_tenant(shop) do
          order = Order.lock.find_by(id: order_id, user_id: buyer_id)
          yield order if order
        end
      end
    end
end
