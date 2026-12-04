require "json"
require "digest"
require "stringio"

token = ENV.fetch("SYNTHETIC_RESTORE_TOKEN")
role = ENV.fetch("SYNTHETIC_RESTORE_ROLE")
root = ENV.fetch("SYNTHETIC_RESTORE_ROOT")
raise "Invalid synthetic capability" unless token.match?(/\A[0-9a-f]{24}\z/) && %w[source restored].include?(role)
config = ActiveRecord::Base.connection_db_config
expected_database = "yoo_restore_#{token}_#{role}_test"
raise "Not isolated synthetic test" unless Rails.env.test? && config.database == expected_database &&
  config.configuration_hash[:host] == "/var/run/postgresql"
ownership = ActiveRecord::Base.connection.select_value(
  "SELECT shobj_description(oid, 'pg_database') FROM pg_database WHERE datname = current_database()")
raise "Database capability lost" unless ownership == token
raise "Root ownership lost" unless File.directory?(root) && !File.symlink?(root) &&
  !File.symlink?(File.join(root, "owner")) && File.read(File.join(root, "owner")) == token
service = ActiveStorage::Blob.service
raise "Unsafe test storage" unless service.instance_of?(ActiveStorage::Service::DiskService) &&
  !service.public? && File.expand_path(service.root) == File.join(root, "#{role}-storage") &&
  !File.symlink?(service.root)
flags = %i[seller_order_export_enabled seller_professional_customer_export_enabled private_export_cleanup_enabled
           private_export_diagnostic_enabled]
raise "An export/cleanup/diagnostic gate is open" unless flags.all? { Rails.configuration.x.public_send(it) == false }
raise "External job or delivery adapter" unless ActiveJob::Base.queue_adapter.is_a?(ActiveJob::QueueAdapters::TestAdapter) &&
  ActionMailer::Base.delivery_method == :test

models = [ SellerOrderExport, SellerProfessionalCustomerExport ]
action = ARGV.fetch(0)
result = ActsAsTenant.without_tenant do
  case action
  when "seed"
    raise "Seed source must be empty" unless role == "source" && User.count.zero? && ActiveStorage::Blob.count.zero?

    2.times do |index|
      user = User.create!(email_address: "restore-#{index}@example.com", password: "password",
        email_verified_at: Time.current, seller: true)
      application = SellerApplication.create!(user: user, status: "accepted")
      shop = Shop.create!(user: user, seller_application: application, name: "Ferme synthétique #{index}")
      session = user.sessions.create!
      ActsAsTenant.with_tenant(shop) do
        customer = ProfessionalCustomer.create!(name: "Cantine synthétique #{index}")
        point = FulfillmentPoint.create!(name: "Ferme", mode: "pickup", location: "Fictive")
        slot = point.fulfillment_slots.create!(shop: shop, starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour,
          closes_at: 1.day.from_now, capacity: 10)
        order = Order.create!(user: user, professional_customer: customer, fulfillment_slot: slot,
          submission_key: SecureRandom.uuid, summary_digest: "synthetic", summary: { "synthetic" => true },
          subtotal_cents: 100, fee_cents: 0, total_cents: 100)
        models.each do |model|
          export = model.create!(shop: shop, user: user, session: session, source_count: 1, shop_context_version: 0,
            ready_at: Time.current, expires_at: index.zero? ? 1.hour.ago : 1.day.from_now)
          blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new("synthetic export #{index}"),
            filename: "synthetic.csv", content_type: "text/csv", identify: false, metadata: { analyzed: true })
          export.file.attach(blob)
          if model == SellerOrderExport
            export.items.create!(shop: shop, order: order)
            SellerOrderExportEvent.create!(shop: shop, actor: user, kind: "orders_csv")
          else
            export.items.create!(shop: shop, professional_customer: customer, source_updated_at: customer.updated_at)
            SellerProfessionalCustomerExportEvent.create!(shop: shop, actor: user, kind: "professional_customers_csv")
          end
        end
      end
    end
    # A non-export attachment must survive the exercise unchanged.
    retained = ActiveStorage::Blob.create_and_upload!(io: StringIO.new("synthetic retained media"),
      filename: "retained.txt", content_type: "text/plain", identify: false, metadata: { analyzed: true })
    ActiveStorage::Attachment.create!(record: User.first!, name: "synthetic_retained", blob: retained)
    %w[orders professional_customers].each do |domain|
      PrivateExportCleanupState.create!(domain: domain, monitoring_started_at: 2.days.ago,
        last_success_at: 1.day.ago, deleted_count: 7)
    end
    { seeded: true }
  when "snapshot"
    excluded = %w[seller_order_exports seller_order_export_items seller_professional_customer_exports
                  seller_professional_customer_export_items active_storage_blobs active_storage_attachments]
    connection = ActiveRecord::Base.connection
    fingerprints = connection.tables.sort.to_h do |table|
      rows = connection.select_all("SELECT * FROM #{connection.quote_table_name(table)}").to_a
      [ table, Digest::SHA256.hexdigest(JSON.generate(rows.map { it.sort.to_h }.sort_by { JSON.generate(it) })) ]
    end
    business = fingerprints.except(*excluded)
    exports = models.to_h { |model| [ model.name, model.order(:id).pluck(:id, :invalidated_at) ] }
    export_attachments = ActiveStorage::Attachment.where(record_type: models.map(&:name), name: "file")
    export_files = export_attachments.joins(:blob).pluck("active_storage_blobs.key")
      .map { "#{it[0, 2]}/#{it[2, 2]}/#{it}" }.sort
    retained_media = {
      attachments: ActiveStorage::Attachment.where.not(id: export_attachments.select(:id)).order(:id).map(&:attributes),
      blobs: ActiveStorage::Blob.where.not(id: export_attachments.select(:blob_id)).order(:id).map(&:attributes)
    }
    { schema: ActiveRecord::Base.connection_pool.migration_context.current_version,
      versions: { ruby: RUBY_VERSION, rails: Rails.version }, tables: fingerprints, business: business,
      retained_media: Digest::SHA256.hexdigest(JSON.generate(retained_media)),
      exports: exports, export_files: export_files }
  when "invalidate"
    raise "Invalidation requires restored copy" unless role == "restored"
    ApplicationRecord.transaction do
      models.each { |model| model.where(invalidated_at: nil).update_all(invalidated_at: Time.current) }
    end
    raise "Invalidation incomplete" unless models.all? { it.where(invalidated_at: nil).none? }
    { invalidated: models.sum(&:count), domains: 2 }
  when "verify_invalidation"
    raise "Not restored copy" unless role == "restored" && models.all? { it.where(invalidated_at: nil).none? }
    denied = 0
    models.each do |model|
      setting = model == SellerOrderExport ? :seller_order_export_enabled : :seller_professional_customer_export_enabled
      workflow = model == SellerOrderExport ? SellerOrderExportWorkflow : SellerProfessionalCustomerExportWorkflow
      # The probe only opens a flag inside this synthetic subprocess; no process serves HTTP.
      Rails.configuration.x.public_send("#{setting}=", true)
      begin
        model.order(:id).each do |export|
          ApplicationRecord.transaction do
            Current.session = export.session
            ActsAsTenant.with_tenant(export.shop) do
              begin
                workflow.download!(id: export.id, shop: export.shop, actor: export.user)
                raise "Old export became downloadable"
              rescue workflow::Invalid => error
                raise "Unexpected rejection" unless error.code == :unavailable

                denied += 1
              end
            end
            raise ActiveRecord::Rollback
          end
        end
      ensure
        Rails.configuration.x.public_send("#{setting}=", false)
        Current.reset
      end
    end
    { denied: denied }
  when "delete"
    raise "Deletion requires invalidated restored copy" unless role == "restored" &&
      models.all? { it.where(invalidated_at: nil).none? }
    lock = File.open(File.join(root, "restore-deletion.lock"), File::RDWR | File::CREAT, 0o600)
    raise "Restore deletion busy" unless lock.flock(File::LOCK_EX | File::LOCK_NB)
    reader = PrivateExportDiskInventory.new(root: service.root)
    reader.validate!
    fault = ENV["SYNTHETIC_RESTORE_FAULT"]
    if fault == "shared"
      export = SellerOrderExport.order(:id).first!
      ActiveStorage::Attachment.find_or_create_by!(record: export, name: "synthetic_restore_shared", blob: export.file.blob)
    elsif fault == "storage"
      service.define_singleton_method(:delete) { |*| raise IOError, "Synthetic outage" }
    end
    jobs = [ SellerOrderExportCleanupJob, SellerProfessionalCustomerExportCleanupJob ]
    jobs.each do |base|
      # Only this test subprocess has the scoped override; global cleanup stays false.
      job_class = Class.new(base) do
        define_singleton_method(:ensure_cleanup_enabled!) do
          raise "Synthetic scope lost" unless Rails.env.test? &&
            ActiveRecord::Base.connection_db_config.database == expected_database &&
            File.read(File.join(root, "owner")) == token
        end
      end
      model = base == SellerOrderExportCleanupJob ? SellerOrderExport : SellerProfessionalCustomerExport
      model.order(:id).pluck(:id).each do |id|
        export = model.find(id)
        attachments = ActiveStorage::Attachment.where(record: export, name: "file").includes(:blob)
        raise "Unexpected restored service" unless attachments.all? { it.blob.service_name == "test" }
        attachments.each { reader.stat(it.blob.key) }
        job_class.new.send(:cleanup_export, id, at: nil, restore: true)
      end
    end
    lock.close
    { remaining: models.sum(&:count) }
  when "remove_shared_fixture"
    raise "Not restored synthetic copy" unless role == "restored"
    ActiveStorage::Attachment.where(record_type: "SellerOrderExport", name: "synthetic_restore_shared").delete_all
    { removed_synthetic_fault: true }
  when "alter_retained_fixture"
    raise "Not restored synthetic copy" unless role == "restored"
    ActiveStorage::Attachment.find_by!(name: "synthetic_retained").blob.update!(filename: "synthetic altered metadata")
    { altered_synthetic_fixture: true }
  else
    raise "Unsupported synthetic action"
  end
end
raise "Gate modified by exercise" unless flags.all? { Rails.configuration.x.public_send(it) == false }
raise "Unexpected deliveries" unless ActionMailer::Base.deliveries.empty?
puts JSON.generate(synthetic_restore: result)
