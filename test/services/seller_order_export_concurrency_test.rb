require "test_helper"
require "timeout"

class SellerOrderExportConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @previous_cleanup_setting = Rails.configuration.x.private_export_cleanup_enabled
    Rails.configuration.x.private_export_cleanup_enabled = true
    @previous_setting = Rails.configuration.x.seller_order_export_enabled
    Rails.configuration.x.seller_order_export_enabled = true
    suffix = SecureRandom.hex(10)
    @owner = User.create!(email_address: "export-owner-#{suffix}@example.com", password: "password",
      email_verified_at: Time.current, seller: true)
    @buyer = User.create!(email_address: "export-buyer-#{suffix}@example.com", password: "password",
      email_verified_at: Time.current)
    @application = SellerApplication.create!(user: @owner, status: "accepted")
    @shop = Shop.create!(user: @owner, seller_application: @application, name: "Ferme synthétique")
    @session = @owner.sessions.create!
    Current.session = @session
    ShopSelection.bootstrap!(user: @owner, session: @session)
    ActsAsTenant.with_tenant(@shop) do
      @point = FulfillmentPoint.create!(name: "Ferme", mode: "pickup", location: "Adresse fictive")
      @slot = @point.fulfillment_slots.create!(shop: @shop, starts_at: 2.days.from_now,
        ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 10)
      @order = Order.create!(user: @buyer, fulfillment_slot: @slot, submission_key: SecureRandom.uuid,
        summary_digest: "synthetic", summary: { "private" => "fictif" }, subtotal_cents: 0, fee_cents: 0, total_cents: 0)
    end
  end

  teardown do
    Rails.configuration.x.seller_order_export_enabled = @previous_setting
    if @shop
      ActsAsTenant.with_tenant(@shop) do
        SellerOrderExport.where(shop_id: @shop.id).pluck(:id).each do |id|
          SellerOrderExportCleanupJob.new.send(:cleanup_export, id, at: 1.year.from_now, restore: false)
        end
        SellerOrderExportEvent.where(shop_id: @shop.id).delete_all
        Order.where(id: @order&.id).delete_all
        FulfillmentSlot.where(id: @slot&.id).delete_all
        FulfillmentPoint.where(id: @point&.id).delete_all
      end
    end
    @session&.delete
    @shop&.delete
    @application&.delete
    @owner&.delete
    @buyer&.delete
    Current.reset
    Rails.configuration.x.private_export_cleanup_enabled = @previous_cleanup_setting
  end

  %w[csv pdf].each do |format|
    test "#{format} download waiting for order anonymization refuses the complete file" do
      export = ActsAsTenant.with_tenant(@shop) { create_export(format) }
      assert_equal(format == "pdf" ? "application/pdf" : "text/csv", export.file.blob.content_type)
      queue = Queue.new
      worker = nil
      Shop.transaction do
        @shop.lock!
        ActsAsTenant.with_tenant(@shop) do
          Order.where(id: @order.id).update_all(user_id: nil, fulfillment_slot_id: nil,
            submission_key: nil, summary_digest: nil, anonymized_at: Time.current)
        end
        worker = download_worker(export.id, queue)
        wait_for_blocking(queue)
      end
      assert_equal :unavailable, Timeout.timeout(30) { worker.value }
    ensure
      worker&.join(30)
    end
  end

  private
    def create_export(format)
      from, to = SellerOrderExportWorkflow.default_dates
      SellerOrderExportWorkflow.create!(shop: @shop, actor: @owner, from: from.iso8601, to: to.iso8601, format: format)
    end

    def download_worker(id, queue)
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          Current.session = Session.find(@session.id)
          ActsAsTenant.with_tenant(@shop) do
            queue << connection.select_value("SELECT pg_backend_pid()")
            begin
              SellerOrderExportWorkflow.download!(id: id, shop: Shop.find(@shop.id), actor: User.find(@owner.id))
              :downloaded
            rescue SellerOrderExportWorkflow::Invalid => error
              error.code
            end
          end
        ensure
          Current.reset
        end
      end
    end

    def wait_for_blocking(queue)
      pid = Timeout.timeout(10) { queue.pop }
      sql = ActiveRecord::Base.sanitize_sql_array([ "SELECT cardinality(pg_blocking_pids(?))", pid ])
      ActiveRecord::Base.uncached do
        Timeout.timeout(10) { sleep 0.02 until ActiveRecord::Base.connection.select_value(sql).to_i.positive? }
      end
    end
end
