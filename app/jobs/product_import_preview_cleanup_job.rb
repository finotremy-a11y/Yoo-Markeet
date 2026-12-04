class ProductImportPreviewCleanupJob < ApplicationJob
  queue_as :default

  def self.discard_after_restore!
    raise "Import previews must be disabled before restore cleanup" if Rails.configuration.x.product_import_preview_enabled

    ActsAsTenant.without_tenant { ProductImportPreview.delete_all }
  end

  # Deliberately unscheduled: enabling periodic cleanup requires a separate deployment decision.
  def perform(at: Time.current)
    ActsAsTenant.without_tenant do
      ProductImportPreview.expired(at).delete_all
    end
  rescue StandardError => error
    Rails.error.report(error, handled: false, context: { job: self.class.name })
    raise
  end
end
