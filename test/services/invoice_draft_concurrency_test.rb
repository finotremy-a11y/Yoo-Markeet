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
      @shop.delete
    end
    @seller_session.destroy!
    @buyer_session.destroy!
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
