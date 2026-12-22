require Rails.root.join("lib/billing_isolated_schema_guard")

class BillingB2bDeliveryProofAccess
  class Unavailable < StandardError; end

  def self.verify!
    raise Unavailable, "B2B proof laboratory is disabled" unless BillingB2bDeliveryProofWorkflow.enabled?

    BillingIsolatedSchemaGuard.verify!
    raise Unavailable, "Active Storage routes must be disabled" unless Rails.configuration.active_storage.draw_routes == false

    configured = ENV["ACTIVE_STORAGE_TEST_ROOT"]
    raise Unavailable, "An explicit private test storage root is required" if configured.blank?

    root = File.expand_path(configured)
    service = ActiveStorage::Blob.services.fetch("test")
    stat = File.stat(root)
    public_root = Rails.root.join("public").realpath.to_s
    unless service.instance_of?(ActiveStorage::Service::DiskService) && !service.public? &&
        File.expand_path(service.root) == root && File.realpath(root) == root &&
        stat.directory? && stat.uid == Process.euid && (stat.mode & 0o077).zero? &&
        root != public_root && !root.start_with?("#{public_root}/") && !public_root.start_with?("#{root}/")
      raise Unavailable, "Private test storage is unavailable"
    end
    Rails.configuration.active_storage.service_configurations.each do |name, configuration|
      config = configuration.with_indifferent_access
      next if name.to_s == "test" || config[:service] != "Disk"

      other = File.expand_path(config.fetch(:root))
      if root == other || root.start_with?("#{other}/") || other.start_with?("#{root}/")
        raise Unavailable, "Test storage overlaps another service"
      end
    end
    true
  rescue BillingIsolatedSchemaGuard::Unavailable, KeyError, SystemCallError => error
    raise Unavailable, "B2B proof laboratory is unavailable", cause: error
  end
end
