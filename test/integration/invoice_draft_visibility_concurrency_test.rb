require "test_helper"
require "pdf/reader"
require "timeout"
require_relative "../test_helpers/professional_scenario_helper"

class InvoiceDraftVisibilityConcurrencyTest < ActionDispatch::IntegrationTest
  include ProfessionalScenarioHelper
  self.use_transactional_tests = false

  setup do
    @original_seller = users(:one).seller?
    build_professional_scenario
    ActsAsTenant.with_tenant(@shop) do
      order = submit_professional_order
      deliver_professional_order(order)
      @note = order.reload.delivery_note
      @access.update!(can_view_invoice_drafts: true, can_view_deliveries: true)
      Current.session = @seller_session
      @draft = InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id,
        month: @note.delivered_at.in_time_zone("Paris").strftime("%Y-%m"),
        note_ids: [ @note.id ], key: "visibility-race")
      @version = InvoiceDraftWorkflow.generate!(actor: @seller, draft_id: @draft.id, key: "visibility-race")
    end
    @snapshot = @version.snapshot.deep_dup
    Current.reset
    @reader = browser_for(@buyer)
    @seller_browser = browser_for(@seller)
    @seller_browser.get seller_professional_customer_path(@customer)
    assert_equal 200, @seller_browser.response.status
    @reader.get invoice_draft_version_path(@draft, @version)
    assert_equal 200, @reader.response.status
    assert_includes @reader.response.body, "Pommes"
  end

  teardown do
    Current.reset
    ActsAsTenant.without_tenant do
      [
        InvoiceDraftEvent, InvoiceDraftVersion, InvoiceDraftDelivery, InvoiceDraft, DeliveryNote,
        OrderEvent, OrderFulfillmentProposal, OrderPriceProposal, OrderCancellationRequest, OrderItem, Order,
        StockMovement, StockReservation, ProductInventory, CartItem, Cart,
        ProfessionalCustomerEvent, ProfessionalCustomerAccess, ProfessionalContact, ProfessionalAddress, ProfessionalCustomer,
        FulfillmentSlot, FulfillmentPoint, ProductPriceRule, Product
      ].each { |model| model.where(shop_id: @shop.id).delete_all }
      @shop.delete
    end
    Session.where(id: [ @seller_session.id, @buyer_session.id, *@browser_session_ids ]).delete_all
    @shop.seller_application.delete
    @seller.update!(seller: @original_seller)
  end

  %i[html pdf].each do |format|
    test "#{format} denies buyer access after the whole professional access is revoked" do
      locked = Queue.new
      release = Queue.new
      revoked = Queue.new
      started = Queue.new
      result = Queue.new
      workers = []
      workers << worker do |connection|
        ApplicationRecord.transaction do
          @seller_browser.patch seller_professional_customer_professional_customer_access_path(@customer, @access)
          raise "revocation failed" unless @seller_browser.response.status == 302
          locked << connection.select_value("SELECT pg_backend_pid()").to_i
          Timeout.timeout(10) { release.pop }
        end
        revoked << true
      rescue StandardError => error
        revoked << error
      end
      begin
        revoker_pid = pop(locked)
        workers << worker do |connection|
          started << connection.select_value("SELECT pg_backend_pid()").to_i
          @reader.get invoice_draft_version_path(@draft, @version, format: format)
          result << [ @reader.response.status, @reader.response.body ]
        rescue StandardError => error
          result << error
        end
        assert_blocked(pop(started), revoker_pid, /"shops".*FOR SHARE/im)
        assert_raises(ThreadError) { result.pop(true) }
        release << true
        assert_equal true, pop(revoked)
        status, text = pop(result)
        assert_equal 404, status
        assert_not_includes text, "Pommes"
        assert_equal @snapshot, ActsAsTenant.with_tenant(@shop) { @version.reload.snapshot }
      ensure
        release << true
        finish_workers(workers)
      end
    end

    test "#{format} rechecks buyer access after a competing withdrawal commits" do
      locked = Queue.new
      release = Queue.new
      revoked = Queue.new
      started = Queue.new
      result = Queue.new
      workers = []
      workers << worker do |connection|
        ApplicationRecord.transaction do
          withdraw_delivery_access
          raise "withdrawal failed" unless @seller_browser.response.status == 302
          locked << connection.select_value("SELECT pg_backend_pid()").to_i
          Timeout.timeout(10) { release.pop }
        end
        revoked << true
      rescue StandardError => error
        revoked << error
      end
      begin
        revoker_pid = pop(locked)
        workers << worker do |connection|
          started << connection.select_value("SELECT pg_backend_pid()").to_i
          @reader.get invoice_draft_version_path(@draft, @version, format: format)
          result << [ @reader.response.status, document_text(format) ]
        rescue StandardError => error
          result << error
        end
        assert_blocked(pop(started), revoker_pid, /"shops".*FOR SHARE/im)
        assert_raises(ThreadError) { result.pop(true) }
        release << true
        assert_equal true, pop(revoked)
        status, text = pop(result)
        assert_equal 200, status
        assert_not_includes text, "Pommes"
        assert_includes text, I18n.t("invoicing.masked_sources")
        assert_equal @snapshot, ActsAsTenant.with_tenant(@shop) { @version.reload.snapshot }
      ensure
        release << true
        finish_workers(workers)
      end
    end

    test "#{format} completes before a later competing withdrawal" do
      checked = Queue.new
      release = Queue.new
      result = Queue.new
      started = Queue.new
      revoked = Queue.new
      workers = []
      workers << worker do |connection|
        pid = connection.select_value("SELECT pg_backend_pid()").to_i
        subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |_name, _start, _finish, _id, payload|
          sql = payload[:sql].to_s
          next unless Thread.current[:observe_document] &&
            sql.match?(/\ASELECT\s+"delivery_notes"\."id"\s+FROM\s+"delivery_notes"/i) &&
            sql.include?('"professional_customer_accesses"')

          Thread.current[:observe_document] = false
          checked << pid
          Timeout.timeout(10) { release.pop }
        end
        begin
          Thread.current[:observe_document] = true
          @reader.get invoice_draft_version_path(@draft, @version, format: format)
          result << [ @reader.response.status, document_text(format) ]
        rescue StandardError => error
          result << error
        ensure
          ActiveSupport::Notifications.unsubscribe(subscriber)
        end
      end
      begin
        reader_pid = pop(checked)
        workers << worker do |connection|
          started << connection.select_value("SELECT pg_backend_pid()").to_i
          withdraw_delivery_access
          revoked << @seller_browser.response.status
        rescue StandardError => error
          revoked << error
        end
        assert_blocked(pop(started), reader_pid, /"shops".*FOR UPDATE/im)
        assert_raises(ThreadError) { revoked.pop(true) }
        release << true
        status, text = pop(result)
        assert_equal 200, status
        assert_includes text, "Pommes"
        assert_equal 302, pop(revoked)
        @reader.get invoice_draft_version_path(@draft, @version, format: format)
        assert_equal 200, @reader.response.status
        assert_not_includes document_text(format), "Pommes"
        assert_equal @snapshot, ActsAsTenant.with_tenant(@shop) { @version.reload.snapshot }
      ensure
        release << true
        finish_workers(workers)
      end
    end
  end

  private
    def browser_for(user)
      @browser_session_ids ||= []
      browser = ActionDispatch::Integration::Session.new(Rails.application)
      cookie = ActionDispatch::TestRequest.create.cookie_jar
      session = user.sessions.create!
      @browser_session_ids << session.id
      cookie.signed[:session_id] = session.id
      browser.cookies["session_id"] = cookie[:session_id]
      browser
    end

    def withdraw_delivery_access
      @seller_browser.post seller_professional_customer_professional_customer_accesses_path(@customer),
        params: { professional_customer_access: { account_email: @buyer.email_address,
          can_order: "1", can_view_deliveries: "0", can_view_invoice_drafts: "1" } }
    end

    def document_text(format)
      return @reader.response.body if format == :html

      PDF::Reader.new(StringIO.new(@reader.response.body)).pages.map(&:text).join("\n")
    end

    def worker(&block)
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          connection.execute("SET statement_timeout = '8s'")
          block.call(connection)
        ensure
          Current.reset
          connection.execute("RESET statement_timeout")
        end
      end
    end

    def pop(queue)
      result = Timeout.timeout(10) { queue.pop }
      raise result if result.is_a?(StandardError)

      result
    end

    def assert_blocked(waiter, blocker, query)
      row = Timeout.timeout(10) do
        loop do
          data = ActiveRecord::Base.connection.uncached do
            ActiveRecord::Base.connection.select_one(<<~SQL)
              SELECT wait_event_type, query, #{Integer(blocker)} = ANY(pg_blocking_pids(pid)) AS blocked
              FROM pg_stat_activity WHERE pid = #{Integer(waiter)}
            SQL
          end
          break data if data && data["blocked"]
          Thread.pass
        end
      end
      assert_equal "Lock", row.fetch("wait_event_type")
      assert_match query, row.fetch("query")
    end

    def finish_workers(workers)
      workers.each do |thread|
        next if thread.join(12)

        thread.kill
        thread.join
        flunk "concurrency worker timed out"
      end
    end
end
