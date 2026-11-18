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

      claimed = false
      event.with_lock do
        next unless event.email_status.in?(%w[pending failed]) && event.email_attempts < 5

        user = User.find_by(id: event.user_id)
        if !user&.personal_history_access? || user.id != shop.user_id || !inventory.reload.low_stock? || user.alert_email_addresses.empty?
          event.update!(email_status: "suppressed")
          next
        end
        event.update!(email_status: "sending", email_attempts: event.email_attempts + 1,
          email_attempted_at: Time.current, last_error_code: nil)
        claimed = true
      end
      return unless claimed

      begin
        StockLowMailer.low_stock(shop.id, inventory.id).deliver_now
        event.update!(email_status: "sent")
      rescue StandardError => error
        # A transport exception may occur after SMTP acceptance; do not blindly resend.
        status = error.is_a?(Net::SMTPFatalError) || error.is_a?(Net::SMTPSyntaxError) ? "failed" : "unknown"
        event.update!(email_status: status, last_error_code: error.class.name.to_s.first(120))
      end
    end
  end
end
