class ServiceNotificationDispatchJob < ApplicationJob
  queue_as :default

  def perform
    ActsAsTenant.without_tenant do
      ServiceNotificationEvent.where(email_status: "sending")
        .where("email_attempted_at < ?", 15.minutes.ago).update_all(email_status: "unknown")
      ServiceNotificationEvent.where(email_status: %w[pending failed])
        .where("email_attempts < 5").find_each do |event|
        if event.kind == "stock_low"
          StockLowNotificationJob.perform_later(event.product_inventory.shop_id, event.product_inventory_id, event.id)
        elsif event.kind == "password_changed"
          ServiceNotificationEmailJob.perform_later(event.id)
        end
      end
    end
  end
end
