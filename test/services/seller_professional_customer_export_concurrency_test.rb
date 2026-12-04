require "test_helper"
require "timeout"

class SellerProfessionalCustomerExportConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @previous_cleanup_setting = Rails.configuration.x.private_export_cleanup_enabled
    Rails.configuration.x.private_export_cleanup_enabled = true
    @previous_setting = Rails.configuration.x.seller_professional_customer_export_enabled
    Rails.configuration.x.seller_professional_customer_export_enabled = true
    @owner = User.create!(email_address: "pro-export-#{SecureRandom.hex(10)}@example.com",
      password: "password", email_verified_at: Time.current, seller: true)
    @application = SellerApplication.create!(user: @owner, status: "accepted")
    @shop = Shop.create!(user: @owner, seller_application: @application, name: "Ferme synthétique")
    @session = @owner.sessions.create!
    Current.session = @session
    ShopSelection.bootstrap!(user: @owner, session: @session)
    @customer = ActsAsTenant.with_tenant(@shop) { ProfessionalCustomer.create!(name: "Client synthétique") }
  end

  teardown do
    Rails.configuration.x.seller_professional_customer_export_enabled = @previous_setting
    ActsAsTenant.with_tenant(@shop) do
      SellerProfessionalCustomerExport.where(shop_id: @shop.id).pluck(:id).each do |id|
        SellerProfessionalCustomerExportCleanupJob.new.send(:cleanup_export, id, at: 1.year.from_now, restore: false)
      end
      SellerProfessionalCustomerExportEvent.where(shop_id: @shop.id).delete_all
      ProfessionalCustomerEvent.where(professional_customer_id: @customer.id).delete_all
      @customer.delete
    end
    @session.delete
    @shop.delete
    @application.delete
    @owner.delete
    Current.reset
    Rails.configuration.x.private_export_cleanup_enabled = @previous_cleanup_setting
  end

  %w[csv pdf].each do |format|
    test "#{format} download blocked by a source update rejects the complete file after commit" do
      export = ActsAsTenant.with_tenant(@shop) do
        SellerProfessionalCustomerExportWorkflow.create!(shop: @shop, actor: @owner, format: format)
      end
      assert_equal(format == "pdf" ? "application/pdf" : "text/csv", export.file.blob.content_type)
      queue = Queue.new
      worker = nil
      ActsAsTenant.with_tenant(@shop) do
        ProfessionalCustomer.transaction do
          @customer.lock!
          @customer.update!(reference: "MODIFIED")
          worker = Thread.new do
            ActiveRecord::Base.connection_pool.with_connection do |connection|
              Current.session = Session.find(@session.id)
              ActsAsTenant.with_tenant(@shop) do
                queue << connection.select_value("SELECT pg_backend_pid()")
                begin
                  SellerProfessionalCustomerExportWorkflow.download!(
                    id: export.id, shop: Shop.find(@shop.id), actor: User.find(@owner.id))
                  :downloaded
                rescue SellerProfessionalCustomerExportWorkflow::Invalid => error
                  error.code
                end
              end
            ensure
              Current.reset
            end
          end
          pid = Timeout.timeout(10) { queue.pop }
          sql = ActiveRecord::Base.sanitize_sql_array([ "SELECT cardinality(pg_blocking_pids(?))", pid ])
          ActiveRecord::Base.uncached do
            Timeout.timeout(10) { sleep 0.02 until ActiveRecord::Base.connection.select_value(sql).to_i.positive? }
          end
        end
      end
      assert_equal :unavailable, Timeout.timeout(30) { worker.value }
    ensure
      worker&.join(30)
    end
  end
end
