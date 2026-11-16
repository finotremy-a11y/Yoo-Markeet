require "test_helper"
require "timeout"

class OrderPriceProposalConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @seller = User.create!(email_address: "price-race-seller-#{SecureRandom.hex(8)}@example.com",
      password: "password", email_verified_at: Time.current, seller: true)
    @buyer = User.create!(email_address: "price-race-buyer-#{SecureRandom.hex(8)}@example.com",
      password: "password", email_verified_at: Time.current)
    @application = SellerApplication.create!(user: @seller, status: "accepted")
    @shop = Shop.create!(user: @seller, seller_application: @application, name: "Price race")
    @seller_session = @seller.sessions.create!
    @buyer_session = @buyer.sessions.create!
    Current.session = @seller_session
    ActsAsTenant.with_tenant(@shop) do
      @product = Product.create!(name: "Product", unit_code: "piece", minimum_quantity: 1, quantity_step: 1, published: true)
      ProductPricing.replace_rules!(product: @product, actor: @seller, values: { "base" => "2.00" })
      ProductInventory.adjust!(product: @product, quantity: 2, movement_type: "receipt", reason: "Receipt", actor: @seller)
      point = FulfillmentPoint.create!(name: "Point", mode: "pickup", location: "Farm")
      slot = point.fulfillment_slots.create!(shop: @shop, starts_at: 2.days.from_now,
        ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 1)
      cart = Cart.create!(user: @buyer)
      cart.cart_items.create!(product: @product, quantity: 1)
      Current.session = @buyer_session
      preview = OrderSubmission.prepare!(actor: @buyer, cart_id: cart.id, slot_id: slot.id)
      @order = OrderSubmission.call(actor: @buyer, accepted_token: preview.fetch(:token))
      Current.session = @seller_session
      @proposal = OrderWorkflow.call(order_id: @order.id, actor: @seller, action: "propose_price_change",
        idempotency_key: "proposal", order_item_id: @order.order_items.sole.id,
        new_unit_price_cents: 301).order_price_proposal
    end
  end

  teardown do
    @buyer_thread&.join(10)
    Current.reset
    ActsAsTenant.without_tenant do
      OrderNotification.where(shop_id: @shop&.id).delete_all
      OrderEvent.where(shop_id: @shop&.id).delete_all
      OrderPriceProposal.where(shop_id: @shop&.id).delete_all
      OrderItem.where(shop_id: @shop&.id).delete_all
      Order.where(shop_id: @shop&.id).delete_all
      StockMovement.where(shop_id: @shop&.id).delete_all
      StockReservation.where(shop_id: @shop&.id).delete_all
      ProductInventory.where(shop_id: @shop&.id).delete_all
      CartItem.where(shop_id: @shop&.id).delete_all
      Cart.where(shop_id: @shop&.id).delete_all
      FulfillmentSlot.where(shop_id: @shop&.id).delete_all
      FulfillmentPoint.where(shop_id: @shop&.id).delete_all
      ProductPriceRule.where(shop_id: @shop&.id).delete_all
      Product.where(shop_id: @shop&.id).delete_all
    end
    @seller_session&.destroy!
    @buyer_session&.destroy!
    @shop&.delete
    @application&.delete
    @seller&.delete
    @buyer&.delete
  end

  test "a refusal committed first prevents a concurrently waiting buyer from changing the price" do
    assert_equal "PostgreSQL", ActiveRecord::Base.connection.adapter_name
    pid_queue = Queue.new
    ActsAsTenant.with_tenant(@shop) do
      Order.transaction do
        OrderWorkflow.call(order_id: @order.id, actor: @seller, action: "refuse",
          idempotency_key: "refuse", reason_code: "unavailable")
        @buyer_thread = Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do |connection|
            Current.session = Session.find(@buyer_session.id)
            ActsAsTenant.with_tenant(Shop.find(@shop.id)) do
              pid_queue << connection.select_value("SELECT pg_backend_pid()")
              OrderWorkflow.call(order_id: @order.id, actor: User.find(@buyer.id), action: "accept_price_change",
                idempotency_key: "consent", price_proposal_id: @proposal.id)
            end
          rescue OrderWorkflow::InvalidTransition
            :stale
          ensure
            Current.reset
          end
        end
        pid = Timeout.timeout(10) { pid_queue.pop }
        Timeout.timeout(10) do
          loop do
            flunk "Buyer decision completed before refusal committed" unless @buyer_thread.alive?
            blocked = ActiveRecord::Base.uncached do
              ActiveRecord::Base.connection.select_value("SELECT cardinality(pg_blocking_pids(#{Integer(pid)}))")
            end
            break if blocked.positive?
            sleep 0.01
          end
        end
      end
      assert_equal :stale, Timeout.timeout(10) { @buyer_thread.value }
      assert_equal "refused", @order.reload.status
      assert_equal 200, @order.total_cents
      assert_equal "voided", @proposal.reload.status
      assert_equal 200, @order.order_items.sole.unit_price_cents
      assert_equal "released", @order.order_items.sole.stock_reservation.status
      assert_empty @order.order_events.where(action: "accept_price_change")
      assert_equal 1, StockMovement.where(movement_type: "release").count
    end
  end
end
