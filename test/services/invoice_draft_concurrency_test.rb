require "test_helper"
require "timeout"
require_relative "../test_helpers/professional_scenario_helper"

class InvoiceDraftConcurrencyTest < ActiveSupport::TestCase
  include ProfessionalScenarioHelper
  self.use_transactional_tests = false

  setup do
    @original_seller = users(:one).seller?
    build_professional_scenario
    ActsAsTenant.with_tenant(@shop) do
      order = submit_professional_order
      deliver_professional_order(order)
      @note = order.reload.delivery_note
    end
    @month = @note.delivered_at.in_time_zone("Paris").strftime("%Y-%m")
    Current.reset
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
      [ ShopStaffEvent, ShopStaffPermission, ShopStaffMembership ].each { |model| model.where(shop_id: @shop.id).delete_all }
      @shop.delete
    end
    @seller_session.destroy!
    @buyer_session.destroy!
    Session.where(id: @revocation_session_id).delete_all if @revocation_session_id
    if @concurrent_staff
      Session.where(user_id: @concurrent_staff.id).delete_all
      @concurrent_staff.delete
    end
    @shop.seller_application.delete
    @seller.update!(seller: @original_seller)
  end

  test "simultaneous preparations cannot include the same delivery twice" do
    results = race do |index|
      InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id, month: @month,
        note_ids: [ @note.id ], key: "race-#{index}")
      :prepared
    rescue InvoiceDraftWorkflow::AlreadyIncluded
      :already_included
    end
    assert_equal [ :already_included, :prepared ], results.sort
    ActsAsTenant.with_tenant(@shop) do
      assert_equal 1, InvoiceDraft.count
      assert_equal 1, InvoiceDraftDelivery.where(delivery_note: @note, released_at: nil).count
      assert_equal [ "prepare" ], InvoiceDraftEvent.pluck(:action)
    end
  end

  test "concurrent preparation retries and generation retries each create only one record" do
    ids = race do
      InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id, month: @month,
        note_ids: [ @note.id ], key: "same").id
    end
    assert_equal 1, ids.uniq.size
    versions = race { InvoiceDraftWorkflow.generate!(actor: @seller, draft_id: ids.first, key: "same").id }
    assert_equal 1, versions.uniq.size
    ActsAsTenant.with_tenant(@shop) do
      assert_equal 1, InvoiceDraftVersion.count
      assert_equal 1, InvoiceDraft.sole.version_count
      assert_equal %w[prepare generate], InvoiceDraftEvent.order(:id).pluck(:action)
    end
  end

  test "concurrent distinct generations receive consecutive immutable version numbers" do
    draft = with_seller do
      InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id, month: @month,
        note_ids: [ @note.id ], key: "prepare")
    end
    numbers = race { |index| InvoiceDraftWorkflow.generate!(actor: @seller, draft_id: draft.id, key: "version-#{index}").number }
    assert_equal [ 1, 2 ], numbers.sort
    ActsAsTenant.with_tenant(@shop) do
      assert_equal 2, draft.reload.version_count
      assert_equal 1, draft.invoice_draft_versions.pluck(:snapshot).uniq.size
      assert_equal 1, InvoiceDraftDelivery.where(delivery_note: @note, released_at: nil).count
    end
  end

  test "generation racing abandonment never leaves a new active inclusion or a generation after abandonment" do
    draft = with_seller do
      InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id, month: @month,
        note_ids: [ @note.id ], key: "prepare")
    end
    results = race do |index|
      if index.zero?
        InvoiceDraftWorkflow.generate!(actor: @seller, draft_id: draft.id, key: "race")
        :generated
      else
        InvoiceDraftWorkflow.abandon!(actor: @seller, draft_id: draft.id)
        :abandoned
      end
    rescue InvoiceDraftWorkflow::InvalidTransition
      :blocked
    end
    assert_includes [ [ :abandoned, :blocked ], [ :abandoned, :generated ] ], results.sort
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "abandoned", draft.reload.status
      assert_equal 0, InvoiceDraftDelivery.where(delivery_note: @note, released_at: nil).count
      assert_equal "abandon", draft.invoice_draft_events.order(:id).last.action
    end
  end

  test "generation racing source retention cannot preserve a stale personal copy" do
    deadline = @note.delivered_at + 60.months
    draft = with_seller do
      InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id, month: @month,
        note_ids: [ @note.id ], key: "prepare")
    end
    race do |index|
      if index.zero?
        InvoiceDraftWorkflow.generate!(actor: @seller, draft_id: draft.id, key: "retention-race")
      else
        RetentionPurge.new(deadline).orders(nil)
      end
    end
    ActsAsTenant.with_tenant(@shop) do
      assert @note.reload.anonymized_at
      assert_nil draft.reload.professional_customer_id
      version = draft.invoice_draft_versions.sole
      content = version.snapshot.fetch("deliveries").sole.fetch("content")
      assert_not content.key?("professional")
      assert_not content.key?("fulfillment")
      assert_equal 352, version.snapshot.fetch("total_cents")
    end
  end

  test "a generation already waiting on the shop lock is refused when invoice permission is withdrawn" do
    draft = with_seller do
      InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id, month: @month,
        note_ids: [ @note.id ], key: "permission-race")
    end
    staff = User.create!(email_address: "invoice-lock-staff@example.com", password: "password", email_verified_at: Time.current)
    @concurrent_staff = staff
    session = staff.sessions.create!
    membership = ActsAsTenant.with_tenant(@shop) do
      member = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      %w[professional_customers invoice_drafts].each do |permission|
        member.permissions.create!(permission:, granted_by: @seller, granted_at: Time.current)
      end
      member
    end
    worker = nil
    backend_pid = Queue.new
    ActsAsTenant.with_tenant(@shop) do
      ActiveRecord::Base.transaction do
        @shop.lock!
        Current.session = @seller_session
        ShopStaffWorkflow.new(actor: @seller, shop: @shop).update_permissions!(membership.id, %w[professional_customers])
        worker = Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do |connection|
            Current.session = Session.find(session.id)
            ActsAsTenant.with_tenant(Shop.find(@shop.id)) do
              backend_pid << connection.select_value("SELECT pg_backend_pid()")
              begin
                InvoiceDraftWorkflow.generate!(actor: staff, draft_id: draft.id, key: "revoked-generation")
                :generated
              rescue Pundit::NotAuthorizedError
                :denied
              end
            end
          ensure
            Current.reset
          end
        end
        pid = Timeout.timeout(10) { backend_pid.pop }
        sql = ActiveRecord::Base.sanitize_sql_array([ "SELECT cardinality(pg_blocking_pids(?))", pid ])
        Timeout.timeout(10) do
          ActiveRecord::Base.uncached do
            sleep 0.02 until ActiveRecord::Base.connection.select_value(sql).to_i.positive?
          end
        end
      end
    end
    assert_equal :denied, Timeout.timeout(30) { worker.value }
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "preparing", draft.reload.status
      assert_empty draft.invoice_draft_versions
      assert_equal [ "prepare" ], draft.invoice_draft_events.pluck(:action)
    end
  ensure
    worker&.join(30)
    Current.reset
  end

  test "monthly preparation waiting for a buyer delivery revocation refuses the selection" do
    ActsAsTenant.with_tenant(@shop) do
      @access.update!(can_view_deliveries: true)
      membership = ShopStaffMembership.create!(user: @buyer, accepted_at: Time.current)
      %w[professional_customers invoice_drafts].each do |permission|
        membership.permissions.create!(permission: permission, granted_by: @seller, granted_at: Time.current)
      end
    end
    browser = ActionDispatch::Integration::Session.new(Rails.application)
    cookie = ActionDispatch::TestRequest.create.cookie_jar
    @revocation_session_id = @seller.sessions.create!.id
    cookie.signed[:session_id] = @revocation_session_id
    browser.cookies["session_id"] = cookie[:session_id]
    routes = Rails.application.routes.url_helpers
    browser.get routes.seller_professional_customer_path(@customer)
    assert_equal 200, browser.response.status
    pids = Queue.new
    worker = nil
    ActsAsTenant.with_tenant(@shop) do
      ActiveRecord::Base.transaction do
        @shop.lock!
        browser.patch routes.seller_professional_customer_professional_customer_access_path(@customer, @access)
        assert_equal 302, browser.response.status
        worker = Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do |connection|
            Current.session = Session.find(@buyer_session.id)
            ActsAsTenant.with_tenant(Shop.find(@shop.id)) do
              pids << connection.select_value("SELECT pg_backend_pid()").to_i
              begin
                InvoiceDraftWorkflow.prepare!(actor: User.find(@buyer.id), customer_id: @customer.id,
                  month: @month, note_ids: [], key: "revoked-month", all_available: true)
                :prepared
              rescue InvoiceDraftWorkflow::InvalidSelection
                :denied
              end
            end
          ensure
            Current.reset
          end
        end
        pid = Timeout.timeout(10) { pids.pop }
        sql = ActiveRecord::Base.sanitize_sql_array([ "SELECT cardinality(pg_blocking_pids(?))", pid ])
        Timeout.timeout(10) do
          ActiveRecord::Base.uncached do
            Thread.pass until ActiveRecord::Base.connection.select_value(sql).to_i.positive?
          end
        end
      end
    end
    assert_equal :denied, Timeout.timeout(30) { worker.value }
    assert ActsAsTenant.with_tenant(@shop) { @access.reload.revoked_at }
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { InvoiceDraft.count }
  ensure
    worker&.join(30)
    Current.reset
  end

  private
    def with_seller
      Current.session = @seller_session
      ActsAsTenant.with_tenant(@shop) { yield }
    ensure
      Current.reset
    end

    def race
      ready, start = Queue.new, Queue.new
      threads = 2.times.map do |index|
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            Current.session = Session.find(@seller_session.id)
            ActsAsTenant.with_tenant(Shop.find(@shop.id)) do
              ready << true
              Timeout.timeout(10) { start.pop }
              yield index
            end
          ensure
            Current.reset
          end
        end
      end
      2.times { Timeout.timeout(10) { ready.pop } }
      2.times { start << true }
      threads.map { |thread| Timeout.timeout(30) { thread.value } }
    ensure
      threads&.each { |thread| thread.join(30) }
    end
end
