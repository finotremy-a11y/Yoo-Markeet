require "test_helper"
require "timeout"

class OrderSubmissionConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  test "concurrent buyers cannot exceed slot capacity or leave partial stock reservations" do
    run_race(capacity: 1, stock: 10)
  end

  test "concurrent buyers cannot exceed stock even when slot capacity remains" do
    run_race(capacity: 2, stock: 3)
  end

  test "concurrent replays of a confirmation create only one order" do
    run_race(capacity: 1, stock: 10, replay: true)
  end

  test "professional buyers compete atomically for the last place" do
    run_race(capacity: 1, stock: 10, professional: true)
  end

  test "two fulfillment consents cannot take the same last place" do
    run_race(capacity: 1, stock: 10, fulfillment_changes: [ 0, 1 ])
  end

  test "fulfillment consent and a new submission compete atomically for the last place" do
    run_race(capacity: 1, stock: 10, fulfillment_changes: [ 0 ])
  end

  test "concurrent replays of fulfillment consent transfer the place only once" do
    run_race(capacity: 1, stock: 10, replay: true, fulfillment_changes: [ 0 ])
  end

  test "two ready pickups compete for the last delivery place without resetting the losing order" do
    run_race(capacity: 1, stock: 10, fulfillment_changes: [ 0, 1 ], ready_delivery: true)
  end

  test "concurrent consent replays reset a ready pickup to preparing only once" do
    run_race(capacity: 1, stock: 10, replay: true, fulfillment_changes: [ 0 ], ready_delivery: true)
  end

  private
  def run_race(capacity:, stock:, replay: false, fulfillment_changes: [], ready_delivery: false, professional: false)
    seller = users(:one)
    original_seller = seller.seller?
    seller.update!(seller: true)
    application = SellerApplication.create!(user: seller, status: "accepted")
    shop = Shop.create!(user: seller, seller_application: application, name: "Order concurrency")
    seller_session = seller.sessions.create!
    buyers = 2.times.map do |index|
      User.create!(email_address: "order-race-#{index}@example.com", password: "password", email_verified_at: Time.current)
    end
    sessions = buyers.map { |buyer| buyer.sessions.create! }
    Current.session = seller_session
    product, slot, carts = ActsAsTenant.with_tenant(shop) do
      product = Product.create!(name: "Apples", unit_code: "piece", minimum_quantity: 1, quantity_step: 1, published: true)
      ProductPricing.replace_rules!(product: product, actor: seller, values: { "base" => "1.00" })
      ProductInventory.adjust!(product: product, quantity: stock.to_s, movement_type: "receipt", reason: "Receipt", actor: seller)
      point = FulfillmentPoint.create!(name: "Farm", mode: ready_delivery ? "delivery" : "pickup", location: "Farm", fee_cents: 0)
      slot = point.fulfillment_slots.create!(shop: shop, starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour,
        closes_at: 1.day.from_now, capacity: capacity)
      carts = buyers.map do |buyer|
        cart = Cart.create!(user: buyer)
        cart.cart_items.create!(product: product, quantity: 2)
        cart
      end
      if professional
        customer = ProfessionalCustomer.create!(name: "Professional race")
        buyers.each_with_index do |buyer, index|
          customer.professional_customer_accesses.create!(shop: shop, user: buyer, can_order: true)
          carts[index].update!(professional_customer: customer)
        end
      end
      [ product, slot, carts ]
    end
    source_slot = ActsAsTenant.with_tenant(shop) do
      source_point = ready_delivery ? FulfillmentPoint.create!(name: "Pickup", mode: "pickup", location: "Farm") : slot.fulfillment_point
      source_point.fulfillment_slots.create!(shop: shop, starts_at: slot.starts_at,
        ends_at: slot.ends_at, closes_at: slot.closes_at, capacity: 2)
    end if fulfillment_changes.any?
    previews = buyers.each_with_index.map do |buyer, index|
      Current.session = sessions[index]
      ActsAsTenant.with_tenant(shop) do
        selected_slot = fulfillment_changes.include?(index) ? source_slot : slot
        OrderSubmission.prepare!(actor: buyer, cart_id: carts[index].id, slot_id: selected_slot.id)
      end
    end
    previews[1] = previews[0] if replay
    proposals = {}
    fulfillment_changes.each do |index|
      ActsAsTenant.with_tenant(shop) do
        Current.session = sessions[index]
        order = OrderSubmission.call(actor: buyers[index], accepted_token: previews[index].fetch(:token))
        Current.session = seller_session
        OrderWorkflow.call(order_id: order.id, actor: seller, action: "accept", idempotency_key: "accept-#{index}",
          final_fulfillment: order.summary.slice("point", "slot_id", "slot"),
          final_fulfillment_at: source_slot.starts_at.iso8601(6))
        if ready_delivery
          %w[prepare mark_ready].each do |action|
            OrderWorkflow.call(order_id: order.id, actor: seller, action: action, idempotency_key: "#{action}-#{index}")
          end
        end
        event = OrderWorkflow.call(order_id: order.id, actor: seller, action: "propose_fulfillment_change",
          idempotency_key: "propose-#{index}", target_slot_id: slot.id,
          final_fulfillment_at: slot.starts_at.iso8601(6), reason: "Change of location")
        proposals[index] = [ order.id, event.order_fulfillment_proposal_id ]
      end
    end

    ready = Queue.new
    start = Queue.new
    threads = buyers.each_index.map do |index|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          effective_index = replay ? 0 : index
          Current.session = Session.find(sessions[effective_index].id)
          ActsAsTenant.with_tenant(Shop.find(shop.id)) do
            ready << true
            Timeout.timeout(10) { start.pop }
            if proposals.key?(effective_index)
              order_id, proposal_id = proposals.fetch(effective_index)
              OrderWorkflow.call(order_id: order_id, actor: User.find(buyers[effective_index].id),
                action: "accept_fulfillment_change", idempotency_key: "consent-#{effective_index}",
                fulfillment_proposal_id: proposal_id)
            else
              OrderSubmission.call(actor: User.find(buyers[effective_index].id), accepted_token: previews[index].fetch(:token))
            end
            :submitted
          rescue OrderSubmission::Unavailable, OrderWorkflow::InvalidTransition
            :unavailable
          ensure
            Current.reset
          end
        end
      end
    end
    2.times { Timeout.timeout(10) { ready.pop } }
    2.times { start << true }
    expected = replay ? [ :submitted, :submitted ] : [ :submitted, :unavailable ]
    assert_equal expected, threads.map { |thread| Timeout.timeout(15) { thread.value } }.sort
    ActsAsTenant.with_tenant(shop) do
      if fulfillment_changes.any?
        assert_equal 1, Order.occupying_slot.where(fulfillment_slot_id: slot.id).count
        assert_equal BigDecimal("2") * fulfillment_changes.size, product.inventory.reload.allocated_quantity
        assert_equal Order.count, StockReservation.count
        new_orders = Order.where(fulfillment_slot_id: slot.id).where.not(id: proposals.values.map(&:first)).count
        assert_equal 1, new_orders + OrderEvent.where(action: "accept_fulfillment_change").count
        if ready_delivery
          assert_equal 1, Order.where(fulfillment_slot_id: slot.id, status: "preparing").count
          assert_equal fulfillment_changes.size - 1, Order.where(fulfillment_slot_id: source_slot.id, status: "ready").count
          assert_equal %w[ready preparing], OrderEvent.find_by!(action: "accept_fulfillment_change").attributes.values_at("from_status", "to_status")
        end
      else
        assert_equal 1, Order.count
        assert_equal 1, OrderItem.count
        assert_equal 1, StockReservation.count
        assert_equal BigDecimal("2"), product.inventory.reload.reserved_quantity
        assert_equal 1, CartItem.count
      end
    end
  ensure
    threads&.each do |thread|
      thread.join(15)
    rescue StandardError
      nil
    end
    Current.reset
    ActsAsTenant.without_tenant do
      OrderEvent.where(shop_id: shop&.id).delete_all if shop
      OrderFulfillmentProposal.where(shop_id: shop&.id).delete_all if shop
      OrderCancellationRequest.where(shop_id: shop&.id).delete_all if shop
      OrderItem.where(shop_id: shop&.id).delete_all if shop
      Order.where(shop_id: shop&.id).delete_all if shop
      StockMovement.where(shop_id: shop&.id).delete_all if shop
      StockReservation.where(shop_id: shop&.id).delete_all if shop
      ProductInventory.where(shop_id: shop&.id).delete_all if shop
      CartItem.where(shop_id: shop&.id).delete_all if shop
      Cart.where(shop_id: shop&.id).delete_all if shop
      ProfessionalCustomerEvent.where(shop_id: shop&.id).delete_all if shop
      ProfessionalCustomerAccess.where(shop_id: shop&.id).delete_all if shop
      ProfessionalCustomer.where(shop_id: shop&.id).delete_all if shop
      FulfillmentSlot.where(shop_id: shop&.id).delete_all if shop
      FulfillmentPoint.where(shop_id: shop&.id).delete_all if shop
      ProductPriceRule.where(shop_id: shop&.id).delete_all if shop
      Product.where(shop_id: shop&.id).delete_all if shop
    end
    sessions&.each(&:destroy!)
    buyers&.each(&:destroy!)
    seller_session&.destroy!
    shop&.delete
    application&.delete
    seller&.update!(seller: original_seller) unless original_seller.nil?
  end
end
