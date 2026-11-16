require "test_helper"

class OrderClosuresTest < ActionDispatch::IntegrationTest
  setup do
    @seller = users(:one)
    @buyer = users(:two)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @seller.update!(seller: true)
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Ferme")
    Current.session = @seller.sessions.create!
    ActsAsTenant.with_tenant(@shop) do
      @product = Product.create!(name: "Pommes", unit_code: "piece", minimum_quantity: 1, quantity_step: 1, published: true)
      ProductPricing.replace_rules!(product: @product, actor: @seller, values: { "base" => "2.00" })
      ProductInventory.adjust!(product: @product, quantity: 3, movement_type: "receipt", reason: "Réception", actor: @seller)
      point = FulfillmentPoint.create!(name: "Ferme", mode: "pickup", location: "Cour")
      @slot = point.fulfillment_slots.create!(shop: @shop, starts_at: 2.days.from_now,
        ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 2)
      @cart = Cart.create!(user: @buyer)
      @cart.cart_items.create!(product: @product, quantity: 1)
    end
    Current.session = @buyer.sessions.create!
    ActsAsTenant.with_tenant(@shop) do
      preview = OrderSubmission.prepare!(actor: @buyer, cart_id: @cart.id, slot_id: @slot.id)
      @order = OrderSubmission.call(actor: @buyer, accepted_token: preview.fetch(:token))
    end
    Current.reset
  end

  test "an active buyer order blocks account closure without cancelling or releasing stock" do
    sign_in_as(@buyer)
    delete account_path, params: { current_password: "password" }
    assert_redirected_to account_path
    assert_equal I18n.t("flash.accounts.orders_pending"), flash[:alert]
    assert @buyer.reload.active?
    assert @buyer.sessions.exists?
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "submitted", @order.reload.status
      assert_equal BigDecimal("1"), @product.inventory.reload.reserved_quantity
      assert_equal "reserved", @order.order_items.sole.stock_reservation.status
    end
  end

  test "an active order blocks the seller's shop closure but not a different shop" do
    sign_in_as(@seller)
    post close_shop_path, params: { current_password: "password" }
    assert_redirected_to shop_path
    assert_equal I18n.t("flash.shops.orders_pending"), flash[:alert]
    assert_nil @shop.reload.closed_at
    assert @seller.reload.seller?
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "submitted", @order.reload.status
      assert_equal BigDecimal("1"), @product.inventory.reload.reserved_quantity
    end

    other = User.create!(email_address: "other-seller@example.com", password: "password", email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: other, status: "accepted")
    other_shop = Shop.create!(user: other, seller_application: application, name: "Autre ferme")
    assert_equal :closed, other_shop.close!(actor: other, password: "password")
    assert other_shop.reload.closed_at?
  end

  test "a refused order allows closure while preserving its historical record" do
    sign_in_as(@seller)
    ActsAsTenant.with_tenant(@shop) do
      OrderWorkflow.call(order_id: @order.id, actor: @seller, action: "refuse",
        reason_code: "unavailable", idempotency_key: "refusal")
    end
    post close_shop_path, params: { current_password: "password" }
    assert_redirected_to shop_path
    assert @shop.reload.closed_at?
    sign_in_as(@buyer)
    delete account_path, params: { current_password: "password" }
    assert_redirected_to root_path
    assert_not @buyer.reload.active?
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "refused", @order.reload.status
      assert_equal @buyer.id, @order.user_id
      assert_equal "released", @order.order_items.sole.stock_reservation.status
      assert_equal BigDecimal("0"), @product.inventory.reload.reserved_quantity
      assert_equal "unavailable", @order.order_events.find_by!(action: "refuse").reason_code
    end
  end
end
