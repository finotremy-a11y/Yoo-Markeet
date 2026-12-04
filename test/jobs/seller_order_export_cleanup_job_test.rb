require "test_helper"
require "stringio"

class SellerOrderExportCleanupJobTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @previous_cleanup_setting = Rails.configuration.x.private_export_cleanup_enabled
    Rails.configuration.x.private_export_cleanup_enabled = true
    @owner = User.create!(email_address: "cleanup-#{SecureRandom.hex(10)}@example.com", password: "password",
      email_verified_at: Time.current, seller: true)
    @application = SellerApplication.create!(user: @owner, status: "accepted")
    @shop = Shop.create!(user: @owner, seller_application: @application, name: "Ferme synthétique")
    @session = @owner.sessions.create!
    ActsAsTenant.with_tenant(@shop) do
      @export = SellerOrderExport.create!(shop: @shop, user: @owner, session: @session,
        shop_context_version: 0, source_count: 0, expires_at: 24.hours.from_now)
      @export.file.attach(io: StringIO.new("synthetic"), filename: "synthetic.csv", content_type: "text/csv",
        identify: false, metadata: { analyzed: true })
      @event = SellerOrderExportEvent.create!(shop: @shop, actor: @owner, kind: "orders_csv")
    end
    @blob = @export.file.blob
    @service = @blob.service
  end

  teardown do
    next unless @shop && @export && @event

    ActsAsTenant.with_tenant(@shop) do
      if SellerOrderExport.exists?(@export.id)
        SellerOrderExportCleanupJob.new.send(:cleanup_export, @export.id, at: 1.year.from_now, restore: false)
      end
      SellerOrderExportEvent.where(id: @event.id).delete_all
    end
    @session.destroy!
    @shop.delete
    @application.delete
    @owner.delete
    Current.reset
    Rails.configuration.x.private_export_cleanup_enabled = @previous_cleanup_setting
  end

  test "deletes only at the deadline, retains the audit, and is idempotent" do
    ActsAsTenant.without_tenant do
      clean(@export.expires_at - 1.second)
      assert @service.exist?(@blob.key)
      assert SellerOrderExport.exists?(@export.id)
      clean(@export.expires_at)
      assert_not @service.exist?(@blob.key)
      assert_not SellerOrderExport.exists?(@export.id)
      assert_not ActiveStorage::Blob.exists?(@blob.id)
      assert SellerOrderExportEvent.exists?(@event.id)
      clean(@export.expires_at)
    end
  end

  test "storage failure keeps metadata and can be retried" do
    original_delete = @service.method(:delete)
    @service.define_singleton_method(:delete) { |_key| raise IOError, "Synthetic storage failure" }
    ActsAsTenant.without_tenant do
      assert_raises(IOError) { clean(@export.expires_at) }
      assert SellerOrderExport.exists?(@export.id)
      assert ActiveStorage::Blob.exists?(@blob.id)
      assert @service.exist?(@blob.key)
    end
    @service.define_singleton_method(:delete, original_delete)
    ActsAsTenant.without_tenant do
      clean(@export.expires_at)
      assert_not @service.exist?(@blob.key)
      assert_not SellerOrderExport.exists?(@export.id)
      assert SellerOrderExportEvent.exists?(@event.id)
    end
  ensure
    @service.define_singleton_method(:delete, original_delete) if original_delete
  end

  test "restore cleanup removes an unexpired synthetic file and preserves its journal" do
    ActsAsTenant.without_tenant do
      SellerOrderExportCleanupJob.new.send(:cleanup_export, @export.id, at: nil, restore: true)
      assert_not @service.exist?(@blob.key)
      assert_not SellerOrderExport.exists?(@export.id)
      assert SellerOrderExportEvent.exists?(@event.id)
    end
  end

  test "restore cleanup refuses to run while the feature is enabled" do
    previous = Rails.configuration.x.seller_order_export_enabled
    Rails.configuration.x.seller_order_export_enabled = true
    assert_raises(RuntimeError) { SellerOrderExportCleanupJob.discard_after_restore! }
    assert @service.exist?(@blob.key)
  ensure
    Rails.configuration.x.seller_order_export_enabled = previous
  end

  private
    def clean(at)
      SellerOrderExportCleanupJob.new.send(:cleanup_export, @export.id, at: at, restore: false)
    end
end
