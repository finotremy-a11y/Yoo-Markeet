class StockLowNotificationJob < ApplicationJob
  queue_as :default

  def perform(shop_id, inventory_id)
    shop = Shop.find(shop_id)
    inventory = ActsAsTenant.with_tenant(shop) { ProductInventory.find_by!(id: inventory_id, shop_id: shop.id) }
    user = shop.user
    return unless user.active? && user.email_verified? && user.service_email_notifications?
    return unless user.alert_email_addresses.any? && inventory.low_stock?

    StockLowMailer.low_stock(shop.id, inventory.id).deliver_now
  end
end
