require "digest"

class PrivateExportDiagnostic
  SERVICE_NAME = "export_diagnostic_test"
  MODELS = { "orders" => SellerOrderExport, "professional_customers" => SellerProfessionalCustomerExport }.freeze
  BATCH_SIZE = 500
  MAX_OBSERVATIONS = 10_000
  MAX_ENTRIES = 30_000
  MAX_SECONDS = 30
  GRACE = 1.hour
  UNCERTAIN = %w[transient changed ambiguous foreign_reference out_of_scope missing_attachment incomplete_upload
    tracked_claim unknown].freeze

  class Disabled < StandardError; end
  class InvalidScope < StandardError; end
  class LimitReached < StandardError; end
  class DiagnosticError < StandardError; end

  def self.call
    unless Rails.configuration.x.private_export_diagnostic_enabled == true && Rails.env.test?
      raise Disabled, "Export diagnostic is restricted to explicitly enabled synthetic testing"
    end

    new.call
  end

  def initialize
    @id = SecureRandom.uuid
    @salt = SecureRandom.hex(32)
    @observations = []
    @errors = []
    @seen_keys = Set.new
    @entries = 0
    @limits = []
  end

  def call
    unless Rails.configuration.x.private_export_diagnostic_enabled == true && Rails.env.test?
      raise Disabled, "Export diagnostic is restricted to explicitly enabled synthetic testing"
    end

    reader = scoped_reader!
    @started_at = Time.current
    @started_clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    @reader = reader
    @status = "complete"
    ActsAsTenant.without_tenant do
      logger = ActiveRecord::Base.logger
      logger ? logger.silence { read_inventory } : read_inventory
    end
    report
  rescue LimitReached
    @status = "partial"
    report
  rescue InvalidScope
    raise
  rescue SystemCallError, IOError, Timeout::Error, PrivateExportDiskInventory::UnsafePath, ActiveRecord::ActiveRecordError => error
    @status = "failed"
    record_error(error_code(error), phase: "inventory")
    report
  end

  private
    def read_inventory
      ActiveRecord::Base.uncached do
        referenced_exports
        dedicated_blobs
        physical_objects
      end
    end

    def scoped_reader!
      configured = ENV["EXPORT_DIAGNOSTIC_TEST_ROOT"].presence
      raise InvalidScope, "An explicit isolated diagnostic root is required" unless configured

      root = File.expand_path(configured)
      service = ActiveStorage::Blob.services.fetch(SERVICE_NAME)
      raise InvalidScope, "Diagnostic service must be private Disk storage" unless
        service.instance_of?(ActiveStorage::Service::DiskService) && !service.public? && File.expand_path(service.root) == root

      Rails.configuration.active_storage.service_configurations.each do |name, configuration|
        config = configuration.with_indifferent_access
        next if name.to_s == SERVICE_NAME || config[:service] != "Disk"

        other = File.expand_path(config.fetch(:root))
        if root == other || root.start_with?("#{other}/") || other.start_with?("#{root}/")
          raise InvalidScope, "Diagnostic storage must not overlap other storage"
        end
      end
      PrivateExportDiskInventory.new(root: root).tap(&:validate!)
    rescue SystemCallError, PrivateExportDiskInventory::UnsafePath
      raise InvalidScope, "Diagnostic root is unavailable or unsafe"
    end

    def referenced_exports
      MODELS.each do |domain, model|
        model.select(:id, :shop_id, :created_at, :updated_at, :ready_at).find_each(batch_size: BATCH_SIZE) do |export|
          check_budget!
          attachments = ActiveStorage::Attachment.where(record_type: model.name, record_id: export.id, name: "file").to_a
          if attachments.empty?
            observe("export:#{domain}:#{export.id}", recent?(export.created_at) ? "transient" : "missing_attachment")
          elsif attachments.size != 1
            observe("export:#{domain}:#{export.id}", "ambiguous")
          else
            blob = ActiveStorage::Blob.find_by(id: attachments.first.blob_id)
            if blob.nil?
              observe("export:#{domain}:#{export.id}", "ambiguous")
            elsif blob.service_name != SERVICE_NAME
              observe("export:#{domain}:#{export.id}", "out_of_scope")
            elsif !@seen_keys.include?(blob.key)
              examine_blob(blob.key)
            end
          end
        end
      end
    end

    def dedicated_blobs
      ActiveStorage::Blob.where(service_name: SERVICE_NAME).in_batches(of: BATCH_SIZE) do |batch|
        batch.pluck(:key).each do |key|
          check_budget!
          examine_blob(key) unless @seen_keys.include?(key)
        end
      end
    end

    def physical_objects
      @reader.each_entry(check: -> { check_entry_budget! }) do |entry|
        if entry[:error]
          record_error(entry[:error], phase: "storage")
          observe("entry:#{@entries}", "unknown")
        elsif !@seen_keys.include?(entry[:key])
          examine_blob(entry[:key])
        end
      end
    end

    def examine_blob(key)
      check_budget!
      @seen_keys << key
      before = snapshot(key)
      first_stat = @reader.stat(key)
      after = snapshot(key)
      second_stat = @reader.stat(key)
      if before != after || first_stat != second_stat
        observe(key, "changed")
        return
      end
      classification, attribution = classify(after, second_stat)
      observe(key, classification, **attribution)
    rescue SystemCallError, IOError, Timeout::Error, PrivateExportDiskInventory::UnsafePath => error
      record_error(error_code(error), phase: "object", token: key)
      observe(key, "unknown")
    end

    def snapshot(key)
      blob = ActiveStorage::Blob.where(key: key).pick(:id, :service_name, :created_at, :byte_size)
      claims = SellerExportRenderClaim.where(staged_blob_key: key)
      claims = claims.or(SellerExportRenderClaim.where(blob_id: blob.first)) if blob
      tracked_claim = claims.exists?
      return { blob: nil, attachments: [], export: nil, derived: false, tracked_claim: tracked_claim } unless blob

      attachments = ActiveStorage::Attachment.where(blob_id: blob.first)
        .order(:id).pluck(:id, :record_type, :record_id, :name)
      attachment = attachments.one? ? attachments.first : nil
      model = attachment && MODELS.values.find { it.name == attachment[1] }
      export = model&.where(id: attachment[2])&.pick(:id, :shop_id, :created_at, :updated_at, :ready_at)
      derived = ActiveStorage::VariantRecord.where(blob_id: blob.first).exists? ||
        ActiveStorage::Attachment.where(record_type: "ActiveStorage::Blob", record_id: blob.first).exists?
      { blob: blob, attachments: attachments, export: export, derived: derived, tracked_claim: tracked_claim }
    end

    def classify(snapshot, stat)
      blob = snapshot[:blob]
      return [ "tracked_claim", {} ] if snapshot[:tracked_claim]
      return [ stat && !recent?(stat[:modified_at]) ? "physical_orphan_candidate" : "transient", {} ] unless blob
      return [ "out_of_scope", {} ] unless blob[1] == SERVICE_NAME
      return [ "ambiguous", {} ] if snapshot[:derived] || snapshot[:attachments].size > 1

      attachment = snapshot[:attachments].first
      export = snapshot[:export]
      if attachment && (!export || attachment[3] != "file")
        return [ "foreign_reference", {} ]
      end
      attribution = export ? { shop_id: export[1], domain: MODELS.find { |_, model| model.name == attachment[1] }.first,
        attribution: "verified_reference" } : {}
      return [ "transient", attribution ] if recent?(blob[2]) || (export && !export[4])
      return [ "missing", attribution ] unless stat
      return [ "incomplete_upload", attribution ] unless stat[:size] == blob[3]
      return [ "unattached_blob_candidate", {} ] unless attachment

      [ "referenced_present", attribution ]
    end

    def recent?(timestamp)
      timestamp > @started_at - GRACE
    end

    def observe(token, classification, shop_id: nil, domain: nil, attribution: "unknown")
      check_budget!
      @status = "partial" if UNCERTAIN.include?(classification)
      @observations << { id: opaque_id(token), observed_at: Time.current.iso8601(6), classification: classification,
        domain: domain, shop_id: shop_id, attribution: attribution }
    end

    def check_budget!
      if @observations.size >= MAX_OBSERVATIONS
        @limits << "observations"
        raise LimitReached
      end
      if Process.clock_gettime(Process::CLOCK_MONOTONIC) - @started_clock >= MAX_SECONDS
        @limits << "duration"
        raise LimitReached
      end
    end

    def check_entry_budget!
      check_budget!
      if @entries >= MAX_ENTRIES
        @limits << "storage_entries"
        raise LimitReached
      end
      @entries += 1
    end

    def opaque_id(token)
      Digest::SHA256.hexdigest("#{@salt}\0#{token}")
    end

    def error_code(error)
      case error
      when Errno::EACCES, Errno::EPERM then "access_denied"
      when Timeout::Error then "timeout"
      when PrivateExportDiskInventory::UnsafePath then "unsafe_path"
      when ActiveRecord::ActiveRecordError then "database_error"
      else "storage_unavailable"
      end
    end

    def record_error(code, phase:, token: nil)
      @errors << { code: code, phase: phase, observation_id: token && opaque_id(token) }
      @status = "partial" unless @status == "failed"
      Rails.error.report(DiagnosticError.new("Export diagnostic: #{code}"), handled: true,
        context: { diagnostic_id: @id, phase: phase, error_code: code })
    end

    def report
      { id: @id, service: SERVICE_NAME, scope: "isolated_synthetic_exports_only",
        started_at: @started_at.iso8601(6), finished_at: Time.current.iso8601(6), status: @status,
        limits_reached: @limits.uniq, storage_entries_examined: @entries,
        counts: @observations.group_by { it[:classification] }.transform_values(&:size),
        errors: @errors, observations: @observations,
        exclusions: [ "general_storage", "unreferenced_legacy_objects", "backups", "hosting" ] }
    end
end
