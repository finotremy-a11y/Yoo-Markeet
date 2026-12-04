class SellerOrderExportCleanupJob < PrivateExportCleanupJob
  def self.ensure_restore_disabled!
    return if Rails.configuration.x.seller_order_export_enabled == false

    raise "Seller order exports must be explicitly disabled before restore cleanup"
  end

  private
    def domain
      "orders"
    end

    def export_model
      SellerOrderExport
    end
end
