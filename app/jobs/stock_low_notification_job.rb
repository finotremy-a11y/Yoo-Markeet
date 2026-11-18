class StockLowNotificationJob < ApplicationJob
  queue_as :default

  def perform(shop_id, inventory_id, event_id = nil)
    ActsAsTenant.without_tenant do
      shop = Shop.find_by(id: shop_id)
      inventory = ProductInventory.find_by(id: inventory_id, shop_id:)
      return unless shop && inventory

      event = if event_id
        ServiceNotificationEvent.find_by(id: event_id, product_inventory_id: inventory.id, kind: "stock_low")
      else
        ServiceNotificationEvent.where(product_inventory_id: inventory.id, kind: "stock_low")
          .where("created_at >= ?", inventory.updated_at).order(id: :desc).first ||
          ServiceNotificationEvent.record_stock!(inventory:,
            event_key: "stock_legacy:#{inventory.id}:#{inventory.updated_at.utc.iso8601(6)}")
      end
      return unless event

      attempt = NotificationEmailAttempt.claim(event, status: :email_status, attempts: :email_attempts,
        started: :email_attempted_at)
      return unless attempt

      ServiceNotificationEvent.transaction do
        user = User.lock("FOR NO KEY UPDATE").find_by(id: event.user_id)
        delivery = ServiceNotificationEvent.lock.find_by(id: event.id)
        return unless NotificationEmailAttempt.current?(delivery, attempt, status: :email_status, attempts: :email_attempts)

        unless user&.personal_history_access? && user.id == shop.reload.user_id &&
            inventory.reload.low_stock? && user.alert_email_addresses.any?
          return delivery.update!(email_status: "suppressed")
        end

        NotificationEmailAttempt.deliver(delivery, status: :email_status) do
          StockLowMailer.low_stock(shop.id, inventory.id).deliver_now
        end
      end
    end
  end
end
