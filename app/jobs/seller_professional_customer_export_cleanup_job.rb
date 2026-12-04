class SellerProfessionalCustomerExportCleanupJob < PrivateExportCleanupJob
  def self.ensure_restore_disabled!
    return if Rails.configuration.x.seller_professional_customer_export_enabled == false

    raise "Seller professional customer exports must be explicitly disabled before restore cleanup"
  end

  private
    def domain
      "professional_customers"
    end

    def export_model
      SellerProfessionalCustomerExport
    end
end
