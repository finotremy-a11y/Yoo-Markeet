require "test_helper"
require "timeout"

class OrderWorkflowConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @seller = User.create!(email_address: "workflow-race-seller@example.com", password: "password",
      seller: true, email_verified_at: Time.current)
    @buyer = User.create!(email_address: "workflow-race-buyer@example.com", password: "password", email_verified_at: Time.current)
    @application = SellerApplication.create!(user: @seller, status: "accepted")
    @shop = Shop.create!(user: @seller, seller_application: @application, name: "Workflow race")
    @seller_session = @seller.sessions.create!
    @buyer_session = @buyer.sessions.create!
    Current.session = @seller_session
    ActsAsTenant.with_tenant(@shop) do
      @product = Product.create!(name: "Race product", unit_code: "piece", minimum_quantity: 1, quantity_step: 1, published: true)
      ProductPricing.replace_rules!(product: @product, actor: @seller, values: { "base" => "2.00" })
      ProductInventory.adjust!(product: @product, quantity: 5, movement_type: "receipt", reason: "Receipt", actor: @seller)
      point = FulfillmentPoint.create!(name: "Farm", mode: "pickup", location: "Farm")
      @slot = point.fulfillment_slots.create!(shop: @shop, starts_at: 2.days.from_now,
        ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 1)
      cart = Cart.create!(user: @buyer)
      cart.cart_items.create!(product: @product, quantity: 2)
      Current.session = @buyer_session
      summary = OrderSubmission.prepare!(actor: @buyer, cart_id: cart.id, slot_id: @slot.id)
      @order = OrderSubmission.call(actor: @buyer, accepted_token: summary.fetch(:token))
    end
  end

  teardown do
    Current.reset
    ActsAsTenant.without_tenant do
      if @shop
        OrderPaymentRecord.where(shop_id: @shop.id).delete_all
        OrderEvent.where(shop_id: @shop.id).delete_all
        OrderCancellationRequest.where(shop_id: @shop.id).delete_all
        OrderItem.where(shop_id: @shop.id).delete_all
        Order.where(shop_id: @shop.id).delete_all
        StockMovement.where(shop_id: @shop.id).delete_all
        StockReservation.where(shop_id: @shop.id).delete_all
        ProductInventory.where(shop_id: @shop.id).delete_all
        CartItem.where(shop_id: @shop.id).delete_all
        Cart.where(shop_id: @shop.id).delete_all
        FulfillmentSlot.where(shop_id: @shop.id).delete_all
        FulfillmentPoint.where(shop_id: @shop.id).delete_all
        ProductPriceRule.where(shop_id: @shop.id).delete_all
        Product.where(shop_id: @shop.id).delete_all
        @shop.delete
      end
    end
    @seller_session&.destroy!
    @buyer_session&.destroy!
    @application&.delete
    @seller&.destroy!
    @buyer&.destroy!
  end

  test "concurrent replays allocate stock and record the decision once" do
    results = race([
      { actor: @seller, session: @seller_session, action: "accept", key: "same" },
      { actor: @seller, session: @seller_session, action: "accept", key: "same" }
    ])
    assert results.all? { |event| event.is_a?(OrderEvent) }
    assert_equal results.first.id, results.last.id
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "accepted", @order.reload.status
      assert_equal BigDecimal("2"), @product.inventory.reload.allocated_quantity
      assert_equal 1, StockMovement.where(movement_type: "allocation").count
      assert_equal 1, @order.order_events.where(action: "accept").count
    end
  end

  test "concurrent payment replays create one event without changing stock" do
    results = race([
      { actor: @seller, session: @seller_session, action: "mark_paid", key: "paid" },
      { actor: @seller, session: @seller_session, action: "mark_paid", key: "paid" }
    ])
    assert results.all? { |event| event.is_a?(OrderEvent) }
    assert_equal results.first.id, results.last.id
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "paid", @order.reload.payment_status
      assert_equal 1, @order.order_events.where(action: "mark_paid").count
      assert_equal "reserved", @order.order_items.sole.stock_reservation.reload.status
      assert_equal BigDecimal("2"), @product.inventory.reload.reserved_quantity
      assert Order.occupying_slot.exists?(@order.id)
      assert_empty StockMovement.where(movement_type: %w[allocation release fulfillment])
    end
  end

  test "racing payment corrections with different reasons cannot reuse one key" do
    ActsAsTenant.with_tenant(@shop) { seller_action("mark_paid") }
    results = race([
      { actor: @seller, session: @seller_session, action: "correct_payment", key: "correct", reason: "First" },
      { actor: @seller, session: @seller_session, action: "correct_payment", key: "correct", reason: "Second" }
    ])
    assert_equal 1, results.count(:invalid_operation)
    assert_equal 1, results.count { |event| event.is_a?(OrderEvent) }
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "pending", @order.reload.payment_status
      assert_equal 1, @order.order_events.where(action: "correct_payment").count
      assert_equal "reserved", @order.order_items.sole.stock_reservation.reload.status
      assert_empty StockMovement.where(movement_type: %w[allocation release fulfillment])
    end
  end

  test "a cancellation request racing with delivery is never silently released or ignored" do
    ActsAsTenant.with_tenant(@shop) do
      seller_action("accept")
      seller_action("prepare")
      seller_action("mark_ready")
    end
    results = race([
      { actor: @seller, session: @seller_session, action: "deliver", key: "deliver" },
      { actor: @buyer, session: @buyer_session, action: "request_cancellation", key: "request" }
    ])
    assert_equal 1, results.count(:invalid)
    ActsAsTenant.with_tenant(@shop) do
      order = @order.reload
      inventory = @product.inventory.reload
      assert_empty StockMovement.where(movement_type: "release")
      if order.status == "delivered"
        assert_equal BigDecimal("3"), inventory.on_hand_quantity
        assert_empty order.order_cancellation_requests.where(status: "pending")
        assert_not Order.ongoing.exists?(order.id)
      else
        assert_equal "ready", order.status
        assert_equal BigDecimal("5"), inventory.on_hand_quantity
        assert_equal BigDecimal("2"), inventory.allocated_quantity
        assert_equal 1, order.order_cancellation_requests.where(status: "pending").count
        assert Order.ongoing.exists?(order.id)
      end
    end
  end

  test "acceptance racing with accepted cancellation releases the slot and stock only once" do
    request = ActsAsTenant.with_tenant(@shop) do
      Current.session = @buyer_session
      OrderWorkflow.call(order_id: @order.id, actor: @buyer, action: "request_cancellation",
        idempotency_key: "request").order_cancellation_request
    end
    results = race([
      { actor: @seller, session: @seller_session, action: "accept", key: "accept" },
      { actor: @seller, session: @seller_session, action: "accept_cancellation", key: "cancel",
        cancellation_request_id: request.id }
    ])
    assert results.any? { |result| result.is_a?(OrderEvent) && result.action == "accept_cancellation" }
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "cancelled", @order.reload.status
      assert_not Order.ongoing.exists?(@order.id)
      assert_not Order.occupying_slot.exists?(@order.id)
      assert_equal "accepted", request.reload.status
      assert_equal BigDecimal("0"), @product.inventory.reload.reserved_quantity
      assert_equal BigDecimal("0"), @product.inventory.allocated_quantity
      assert_equal 1, StockMovement.where(movement_type: "release").count
      assert_operator StockMovement.where(movement_type: "allocation").count, :<=, 1
    end
  end

  private
    def seller_action(action)
      Current.session = @seller_session
      options = action == "accept" ? fulfillment_options : {}
      OrderWorkflow.call(order_id: @order.id, actor: @seller, action: action, idempotency_key: action, **options)
    end

    def fulfillment_options
      { final_fulfillment_at: @order.summary.fetch("slot").fetch("starts_at"),
        final_fulfillment: @order.summary.slice("point", "slot_id", "slot") }
    end

    def race(operations)
      ready = Queue.new
      start = Queue.new
      threads = operations.map do |operation|
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            Current.session = Session.find(operation.fetch(:session).id)
            ActsAsTenant.with_tenant(Shop.find(@shop.id)) do
              ready << true
              Timeout.timeout(10) { start.pop }
              OrderWorkflow.call(
                order_id: @order.id, actor: User.find(operation.fetch(:actor).id),
                action: operation.fetch(:action), idempotency_key: operation.fetch(:key),
                cancellation_request_id: operation[:cancellation_request_id], reason: operation[:reason],
                **(operation.fetch(:action) == "accept" ? fulfillment_options : {})
              )
            rescue OrderWorkflow::InvalidOperation
              :invalid_operation
            rescue OrderWorkflow::InvalidTransition
              :invalid
            ensure
              Current.reset
            end
          end
        end
      end
      2.times { Timeout.timeout(10) { ready.pop } }
      2.times { start << true }
      threads.map { |thread| Timeout.timeout(15) { thread.value } }
    ensure
      threads&.each do |thread|
        thread.join(15)
      rescue StandardError
        nil
      end
    end
end
