class ServiceNotificationDispatchJob < ApplicationJob
  queue_as :default

  def perform
    ActsAsTenant.without_tenant do
      NotificationEmailAttempt.recover(ServiceNotificationEvent.all, status: :email_status, started: :email_attempted_at)
      ServiceNotificationEvent.where(email_status: "pending", email_attempts: ...NotificationEmailAttempt::LIMIT).find_each do |event|
        if event.kind == "stock_low"
          StockLowNotificationJob.perform_later(event.product_inventory.shop_id, event.product_inventory_id, event.id)
        elsif event.kind == "password_changed"
          ServiceNotificationEmailJob.perform_later(event.id)
        end
      end
    end
  end
end
