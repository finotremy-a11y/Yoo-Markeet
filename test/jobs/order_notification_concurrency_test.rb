require "test_helper"
require "timeout"

class OrderNotificationConcurrencyTest < ActiveJob::TestCase
  self.use_transactional_tests = false

  setup do
    @seller = User.create!(email_address: "notification-race-seller@example.com", password: "password",
      seller: true, email_verified_at: Time.current)
    @buyer = User.create!(email_address: "notification-race-buyer@example.com", password: "password", email_verified_at: Time.current)
    @application = SellerApplication.create!(user: @seller, status: "accepted")
    @shop = Shop.create!(user: @seller, seller_application: @application, name: "Notification race")
    @seller_session = @seller.sessions.create!
    @buyer_session = @buyer.sessions.create!
    Current.session = @seller_session
    ActsAsTenant.with_tenant(@shop) do
      @product = Product.create!(name: "Product", unit_code: "piece", minimum_quantity: 1, quantity_step: 1, published: true)
      ProductPricing.replace_rules!(product: @product, actor: @seller, values: { "base" => "2.00" })
      ProductInventory.adjust!(product: @product, quantity: 5, movement_type: "receipt", reason: "Receipt", actor: @seller)
      point = FulfillmentPoint.create!(name: "Farm", mode: "pickup", location: "Farm")
      @slot = point.fulfillment_slots.create!(shop: @shop, starts_at: 3.days.from_now,
        ends_at: 3.days.from_now + 1.hour, closes_at: 2.days.from_now, capacity: 1)
      cart = Cart.create!(user: @buyer)
      cart.cart_items.create!(product: @product, quantity: 2)
      Current.session = @buyer_session
      preview = OrderSubmission.prepare!(actor: @buyer, cart_id: cart.id, slot_id: @slot.id)
      @order = OrderSubmission.call(actor: @buyer, accepted_token: preview.fetch(:token))
      Order.where(id: @order.id).update_all(created_at: 49.hours.ago)
    end
    ActionMailer::Base.deliveries.clear
  end

  teardown do
    Current.reset
    ActsAsTenant.without_tenant do
      if @shop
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

  test "concurrent scans create each reminder once without altering stock" do
    race(-> { OrderNotificationDispatchJob.perform_now }, -> { OrderNotificationDispatchJob.perform_now })
    ActsAsTenant.with_tenant(@shop) do
      assert_equal 1, OrderNotification.where(kind: "submit").count
      assert_equal 1, OrderNotification.where(kind: "order_reminder_24").count
      assert_equal 1, OrderNotification.where(kind: "order_unanswered_48").count
      assert_equal "submitted", @order.reload.status
      assert_equal BigDecimal("2"), @product.inventory.reload.reserved_quantity
      assert Order.occupying_slot.exists?(@order.id)
    end
  end

  test "a decision racing with the deadline leaves no deliverable stale reminder" do
    decision = lambda do
      Current.session = Session.find(@seller_session.id)
      ActsAsTenant.with_tenant(Shop.find(@shop.id)) do
        OrderWorkflow.call(order_id: @order.id, actor: User.find(@seller.id), action: "accept", idempotency_key: "accept",
          final_fulfillment_at: @order.summary.fetch("slot").fetch("starts_at"),
          final_fulfillment: @order.summary.slice("point", "slot_id", "slot"))
      end
    end
    race(-> { OrderNotificationDispatchJob.perform_now }, decision)
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "accepted", @order.reload.status
      reminder = OrderNotification.find_by(kind: "order_reminder_24")
      if reminder
        OrderNotificationEmailJob.perform_now(@shop.id, reminder.id)
        assert reminder.reload.email_suppressed_at
      end
      assert_empty ActionMailer::Base.deliveries
      assert_equal BigDecimal("2"), @product.inventory.reload.allocated_quantity
      assert_equal BigDecimal("5"), @product.inventory.on_hand_quantity
      assert Order.occupying_slot.exists?(@order.id)
    end
  end

  test "concurrent delivery retries send and record one email" do
    OrderNotificationDispatchJob.perform_now
    notification = ActsAsTenant.with_tenant(@shop) { OrderNotification.find_by!(kind: "order_reminder_24") }
    send_mail = -> { OrderNotificationEmailJob.perform_now(@shop.id, notification.id) }
    race(send_mail, send_mail)
    assert_equal 1, ActionMailer::Base.deliveries.count
    assert_equal [ @seller.email_address ], ActionMailer::Base.deliveries.first.to
    assert_equal 1, notification.reload.email_attempts
    assert notification.email_delivered_at
  end

  private
    def race(*operations)
      ready = Queue.new
      start = Queue.new
      threads = operations.map do |operation|
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            ready << true
            Timeout.timeout(10) { start.pop }
            operation.call
          ensure
            Current.reset
          end
        end
      end
      operations.size.times { Timeout.timeout(10) { ready.pop } }
      operations.size.times { start << true }
      threads.map { |thread| Timeout.timeout(15) { thread.value } }
    ensure
      threads&.each do |thread|
        thread.join(15)
      rescue StandardError
        nil
      end
    end
end
