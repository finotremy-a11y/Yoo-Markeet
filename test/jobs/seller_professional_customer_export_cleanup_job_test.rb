require "test_helper"
require "stringio"

class SellerProfessionalCustomerExportCleanupJobTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @previous_cleanup_setting = Rails.configuration.x.private_export_cleanup_enabled
    Rails.configuration.x.private_export_cleanup_enabled = true
    @owner = User.create!(email_address: "pro-cleanup-#{SecureRandom.hex(10)}@example.com", password: "password",
      email_verified_at: Time.current, seller: true)
    @application = SellerApplication.create!(user: @owner, status: "accepted")
    @shop = Shop.create!(user: @owner, seller_application: @application, name: "Ferme synthétique")
    @session = @owner.sessions.create!
    ActsAsTenant.with_tenant(@shop) do
      @export = SellerProfessionalCustomerExport.create!(shop: @shop, user: @owner, session: @session,
        shop_context_version: 0, source_count: 0, expires_at: 24.hours.from_now)
      @export.file.attach(io: StringIO.new("synthetic"), filename: "synthetic.csv", content_type: "text/csv",
        identify: false, metadata: { analyzed: true })
      @event = SellerProfessionalCustomerExportEvent.create!(shop: @shop, actor: @owner,
        kind: "professional_customers_csv")
    end
    @blob = @export.file.blob
    @service = @blob.service
  end

  teardown do
    next unless @shop && @export && @event

    ActsAsTenant.with_tenant(@shop) do
      @extra_attachment&.delete
      @variant&.delete
      if SellerProfessionalCustomerExport.exists?(@export.id)
        SellerProfessionalCustomerExportCleanupJob.new.send(:cleanup_export, @export.id, at: 1.year.from_now,
          restore: false)
      end
      if @customer
        ProfessionalCustomerEvent.where(professional_customer_id: @customer.id).delete_all
        @customer.delete
      end
      SellerProfessionalCustomerExportEvent.where(id: @event.id).delete_all
    end
    @session.destroy!
    @shop.delete
    @application.delete
    @owner.delete
    Current.reset
    Rails.configuration.x.private_export_cleanup_enabled = @previous_cleanup_setting
  end

  test "cleans at expiry and retains the immutable journal" do
    ActsAsTenant.without_tenant do
      clean(@export.expires_at - 1.second)
      assert @service.exist?(@blob.key)
      clean(@export.expires_at)
      assert_not @service.exist?(@blob.key)
      assert_not SellerProfessionalCustomerExport.exists?(@export.id)
      assert_not ActiveStorage::Blob.exists?(@blob.id)
      assert SellerProfessionalCustomerExportEvent.exists?(@event.id)
      assert_raises(ActiveRecord::ReadOnlyRecord) { @event.delete }
      clean(@export.expires_at)
    end
  end

  test "storage failure preserves metadata for retry" do
    original_delete = @service.method(:delete)
    @service.define_singleton_method(:delete) { |_key| raise IOError, "Synthetic storage failure" }
    ActsAsTenant.without_tenant do
      assert_raises(IOError) { clean(@export.expires_at) }
      assert SellerProfessionalCustomerExport.exists?(@export.id)
      assert ActiveStorage::Blob.exists?(@blob.id)
      assert @service.exist?(@blob.key)
    end
    @service.define_singleton_method(:delete, original_delete)
    ActsAsTenant.without_tenant do
      clean(@export.expires_at)
      assert_not @service.exist?(@blob.key)
      assert_not SellerProfessionalCustomerExport.exists?(@export.id)
    end
  ensure
    @service.define_singleton_method(:delete, original_delete) if original_delete
  end

  test "refuses shared blobs and derivatives without deleting metadata or bytes" do
    @extra_attachment = ActiveStorage::Attachment.create!(record: @export, name: "other", blob: @blob)
    ActsAsTenant.without_tenant do
      assert_raises(PrivateExportCleanupJob::UnsafeBlobError) { clean(@export.expires_at) }
      @extra_attachment.delete
      @extra_attachment = nil
      @variant = ActiveStorage::VariantRecord.create!(blob: @blob, variation_digest: "synthetic")
      assert_raises(PrivateExportCleanupJob::UnsafeBlobError) { clean(@export.expires_at) }
      assert @service.exist?(@blob.key)
      assert SellerProfessionalCustomerExport.exists?(@export.id)
      assert ActiveStorage::Blob.exists?(@blob.id)
    end
  end

  test "restore guard requires explicit disablement and targeted restore preserves journal" do
    previous = Rails.configuration.x.seller_professional_customer_export_enabled
    Rails.configuration.x.seller_professional_customer_export_enabled = nil
    assert_raises(RuntimeError) { SellerProfessionalCustomerExportCleanupJob.ensure_restore_disabled! }
    Rails.configuration.x.seller_professional_customer_export_enabled = true
    assert_raises(RuntimeError) { SellerProfessionalCustomerExportCleanupJob.discard_after_restore! }
    Rails.configuration.x.seller_professional_customer_export_enabled = false
    SellerProfessionalCustomerExportCleanupJob.ensure_restore_disabled!
    ActsAsTenant.without_tenant do
      SellerProfessionalCustomerExportCleanupJob.new.send(:cleanup_export, @export.id, at: nil, restore: true)
      assert_not @service.exist?(@blob.key)
      assert SellerProfessionalCustomerExportEvent.exists?(@event.id)
    end
  ensure
    Rails.configuration.x.seller_professional_customer_export_enabled = previous
  end

  test "outer rollback removes pending files before and after attachment" do
    [ false, true ].each do |attach|
      pending = nil
      ActsAsTenant.with_tenant(@shop) do
        SellerProfessionalCustomerExport.transaction do
          export = SellerProfessionalCustomerExport.create!(shop: @shop, user: @owner, session: @session,
            shop_context_version: 0, source_count: 0, expires_at: 1.day.from_now)
          pending = ActiveStorage::Blob.create_before_direct_upload!(
            filename: "pending.csv", byte_size: 9, checksum: "CwF7dA2NQnX2xzZ1OC4Z+w==", content_type: "text/csv"
          )
          export.pending_export_blob = pending
          pending.service.upload(pending.key, StringIO.new("synthetic"))
          export.file.attach(pending) if attach
          raise ActiveRecord::Rollback
        end
      end
      assert_not pending.service.exist?(pending.key)
      assert_not ActiveStorage::Blob.exists?(pending.id)
    end
  end

  test "source snapshots require a timestamp, a unique customer and the same shop" do
    ActsAsTenant.with_tenant(@shop) do
      @customer = ProfessionalCustomer.create!(shop: @shop, name: "Client synthétique")
      item = @export.items.new(shop: @shop, professional_customer: @customer)
      assert_not item.valid?
      item.source_updated_at = @customer.updated_at
      item.save!
      duplicate = @export.items.new(shop: @shop, professional_customer: @customer,
        source_updated_at: @customer.updated_at)
      assert_not duplicate.valid?
      other_shop_customer = ProfessionalCustomer.new(shop_id: @shop.id + 100_000, name: "Autre client")
      mismatched = @export.items.new(shop: @shop, professional_customer: other_shop_customer,
        source_updated_at: Time.current)
      assert_not mismatched.valid?
      assert mismatched.errors.of_kind?(:professional_customer, :invalid)
    end
  end

  test "a later rollback cannot delete a committed file" do
    ActsAsTenant.with_tenant(@shop) do
      SellerProfessionalCustomerExport.transaction do
        @export.pending_export_blob = @blob
        @export.update!(ready_at: Time.current)
      end
      assert_nil @export.pending_export_blob
      SellerProfessionalCustomerExport.transaction do
        @export.update!(invalidated_at: Time.current)
        raise ActiveRecord::Rollback
      end
      assert @service.exist?(@blob.key)
    end
  end

  test "rollback reports and raises a pending file deletion failure" do
    reported = nil
    pending = Object.new
    pending.define_singleton_method(:delete) { raise IOError, "Synthetic storage failure" }
    error_reporter = Rails.error
    original_report = error_reporter.method(:report)
    error_reporter.define_singleton_method(:report) { |error, **options| reported = [ error, options ] }
    ActsAsTenant.with_tenant(@shop) do
      assert_raises(IOError) do
        SellerProfessionalCustomerExport.transaction do
          export = SellerProfessionalCustomerExport.create!(shop: @shop, user: @owner, session: @session,
            shop_context_version: 0, source_count: 0, expires_at: 1.day.from_now)
          export.pending_export_blob = pending
          raise ActiveRecord::Rollback
        end
      end
    end
    assert_instance_of IOError, reported.first
    assert_equal false, reported.last[:handled]
    assert_equal "SellerProfessionalCustomerExport", reported.last[:context][:model]
  ensure
    error_reporter.define_singleton_method(:report, original_report) if original_report
  end

  private
    def clean(at)
      SellerProfessionalCustomerExportCleanupJob.new.send(:cleanup_export, @export.id, at: at, restore: false)
    end
end
