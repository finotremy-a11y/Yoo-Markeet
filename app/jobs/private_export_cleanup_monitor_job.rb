class PrivateExportCleanupMonitorJob < ApplicationJob
  queue_as :default

  class Alert < StandardError; end

  def perform(at: Time.current)
    PrivateExportCleanupJob.ensure_cleanup_enabled!
    ActsAsTenant.without_tenant do
      { "orders" => SellerOrderExport, "professional_customers" => SellerProfessionalCustomerExport }.each do |domain, model|
        state = PrivateExportCleanupState.find_by(domain: domain)
        unless state
          report(domain, "not_initialized")
          next
        end

        oldest = model.expired_or_invalidated(at).minimum("LEAST(expires_at, COALESCE(invalidated_at, expires_at))")
        state.oldest_due_at = oldest
        state.alerts(at: at).each { report(domain, it) }
      end
    end
  end

  private
    def report(domain, code)
      Rails.error.report(Alert.new("Export cleanup alert: #{code}"), handled: true,
        severity: :error, context: { export_domain: domain, alert_code: code })
    end
end
