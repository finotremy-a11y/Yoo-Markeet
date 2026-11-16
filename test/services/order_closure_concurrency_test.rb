require "test_helper"
require "timeout"

class OrderClosureConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  test "account and shop closures wait for an in-flight order and leave its reservation intact" do
    assert_equal "PostgreSQL", ActiveRecord::Base.connection.adapter_name
    seller = users(:one)
    original_seller = seller.seller?
    seller.update!(seller: true)
    application = SellerApplication.create!(user: seller, status: "accepted")
    shop = Shop.create!(user: seller, seller_application: application, name: "Ferme")
    buyer = User.create!(email_address: "closure-race-#{SecureRandom.hex(8)}@example.com",
      password: "password", email_verified_at: Time.current)
    seller_session = seller.sessions.create!
    buyer_session = buyer.sessions.create!
    Current.session = seller_session
    product, slot, cart = ActsAsTenant.with_tenant(shop) do
      product = Product.create!(name: "Pommes", unit_code: "piece", minimum_quantity: 1, quantity_step: 1, published: true)
      ProductPricing.replace_rules!(product: product, actor: seller, values: { "base" => "2.00" })
      ProductInventory.adjust!(product: product, quantity: 3, movement_type: "receipt", reason: "Réception", actor: seller)
      point = FulfillmentPoint.create!(name: "Ferme", mode: "pickup", location: "Cour")
      slot = point.fulfillment_slots.create!(shop: shop, starts_at: 2.days.from_now,
        ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 2)
      cart = Cart.create!(user: buyer)
      cart.cart_items.create!(product: product, quantity: 1)
      [ product, slot, cart ]
    end
    Current.session = buyer_session
    pid_queue = Queue.new
    closure_thread = nil
    shop_thread = nil
    User.transaction do
      User.lock.find(buyer.id)
      ActsAsTenant.with_tenant(shop) do
        preview = OrderSubmission.prepare!(actor: buyer, cart_id: cart.id, slot_id: slot.id)
        OrderSubmission.call(actor: buyer, accepted_token: preview.fetch(:token))
      end
      closure_thread = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          pid_queue << connection.select_value("SELECT pg_backend_pid()")
          AccountClosure.call(user: User.find(buyer.id), password: "password")
        end
      end
      shop_thread = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          pid_queue << connection.select_value("SELECT pg_backend_pid()")
          Shop.find(shop.id).close!(actor: User.find(seller.id), password: "password")
        end
      end
      2.times do
        pid = Timeout.timeout(10) { pid_queue.pop }
        Timeout.timeout(10) do
          loop do
            flunk "A closure completed before the order transaction committed" unless closure_thread.alive? && shop_thread.alive?
            blockers = ActiveRecord::Base.uncached do
              ActiveRecord::Base.connection.select_value("SELECT cardinality(pg_blocking_pids(#{Integer(pid)}))")
            end
            break if blockers.positive?
            sleep 0.01
          end
        end
      end
    end
    assert_equal :orders_pending, Timeout.timeout(10) { closure_thread.value }
    assert_equal :orders_pending, Timeout.timeout(10) { shop_thread.value }
    assert buyer.reload.active?
    assert_nil shop.reload.closed_at
    ActsAsTenant.with_tenant(shop) do
      assert_equal "submitted", Order.sole.status
      assert_equal BigDecimal("1"), product.inventory.reload.reserved_quantity
      assert_equal "reserved", OrderItem.sole.stock_reservation.status
    end
  ensure
    closure_thread&.join(10)
    shop_thread&.join(10)
    Current.reset
    ActsAsTenant.without_tenant do
      OrderCancellationRequest.where(shop_id: shop&.id).delete_all if shop
      OrderEvent.where(shop_id: shop&.id).delete_all if shop
      OrderItem.where(shop_id: shop&.id).delete_all if shop
      Order.where(shop_id: shop&.id).delete_all if shop
      StockMovement.where(shop_id: shop&.id).delete_all if shop
      StockReservation.where(shop_id: shop&.id).delete_all if shop
      ProductInventory.where(shop_id: shop&.id).delete_all if shop
      CartItem.where(shop_id: shop&.id).delete_all if shop
      Cart.where(shop_id: shop&.id).delete_all if shop
      FulfillmentSlot.where(shop_id: shop&.id).delete_all if shop
      FulfillmentPoint.where(shop_id: shop&.id).delete_all if shop
      ProductPriceRule.where(shop_id: shop&.id).delete_all if shop
      Product.where(shop_id: shop&.id).delete_all if shop
    end
    buyer_session&.destroy!
    seller_session&.destroy!
    buyer&.destroy!
    shop&.delete
    application&.delete
    seller&.update!(seller: original_seller) unless original_seller.nil?
  end
end
