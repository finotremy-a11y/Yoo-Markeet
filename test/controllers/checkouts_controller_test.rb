require "test_helper"

class CheckoutsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @previous_flag = Rails.configuration.x.order_checkout_enabled
    Rails.configuration.x.order_checkout_enabled = true
    @seller = users(:one)
    @buyer = users(:two)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @seller.update!(seller: true)
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Ferme")
    Current.session = @seller.sessions.create!
    ActsAsTenant.with_tenant(@shop) do
      @product = Product.create!(name: "Farine", unit_code: "kg", minimum_quantity: "0.5",
        quantity_step: "0.5", published: true)
      ProductPricing.replace_rules!(product: @product, actor: @seller, values: { "base" => "2.01" })
      ProductInventory.adjust!(product: @product, quantity: 3, movement_type: "receipt", reason: "Réception", actor: @seller)
      point = FulfillmentPoint.create!(name: "Ferme", mode: "pickup", location: "Cour", fee_cents: 50)
      @slot = point.fulfillment_slots.create!(shop: @shop, starts_at: 2.days.from_now,
        ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 2)
      @cart = Cart.create!(user: @buyer)
      @cart.cart_items.create!(product: @product, quantity: "0.5")
    end
    sign_in_as(@buyer)
  end

  teardown do
    Rails.configuration.x.order_checkout_enabled = @previous_flag
    Current.reset
  end

  test "buyer chooses a point, reviews exact totals, then submits once" do
    get new_cart_checkout_path(@cart)
    assert_response :success
    assert_select "h2", /Ferme/
    post cart_checkout_path(@cart), params: { slot_id: @slot.id }
    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_includes response.body, Money.new(101, "EUR").format
    assert_includes response.body, Money.new(50, "EUR").format
    assert_includes response.body, Money.new(151, "EUR").format
    token = css_select('input[name="accepted_token"]').sole["value"]
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { StockReservation.count }
    post orders_path, params: { cart_id: @cart.id, accepted_token: token }
    order = ActsAsTenant.with_tenant(@shop) { Order.sole }
    assert_redirected_to order_path(order)
    assert_equal 151, order.total_cents
    assert_equal BigDecimal("0.5"), ActsAsTenant.with_tenant(@shop) { @product.inventory.reload.reserved_quantity }
    post orders_path, params: { cart_id: @cart.id, accepted_token: token }
    assert_redirected_to order_path(order)
    assert_equal 1, ActsAsTenant.with_tenant(@shop) { Order.count }
  end

  test "a changed price requires a new review without reserving stock" do
    post cart_checkout_path(@cart), params: { slot_id: @slot.id }
    token = css_select('input[name="accepted_token"]').sole["value"]
    sign_in_as(@seller)
    ActsAsTenant.with_tenant(@shop) do
      ProductPricing.replace_rules!(product: @product, actor: @seller, values: { "base" => "3.00" })
    end
    sign_in_as(@buyer)
    post orders_path, params: { cart_id: @cart.id, accepted_token: token }
    assert_redirected_to new_cart_checkout_path(@cart)
    assert_equal I18n.t("checkout.changed"), flash[:alert]
    ActsAsTenant.with_tenant(@shop) do
      assert_empty Order.all
      assert_empty StockReservation.all
      assert_equal 1, @cart.cart_items.count
    end
  end

  test "checkout is disabled by default and requires an authorized verified buyer" do
    Rails.configuration.x.order_checkout_enabled = false
    get new_cart_checkout_path(@cart)
    assert_response :not_found
    post orders_path, params: { cart_id: @cart.id, accepted_token: "invalid" }
    assert_response :not_found

    Rails.configuration.x.order_checkout_enabled = true
    @buyer.update!(email_verified_at: nil)
    get new_cart_checkout_path(@cart)
    assert_redirected_to account_path
    assert_equal I18n.t("flash.accounts.email_verification_required"), flash[:alert]
    sign_in_as(@seller)
    get new_cart_checkout_path(@cart)
    assert_response :not_found
  end

  test "inactive and expired slots are not offered" do
    ActsAsTenant.with_tenant(@shop) { @slot.update!(active: false) }
    get new_cart_checkout_path(@cart)
    assert_response :success
    assert_includes response.body, I18n.t("checkout.no_slots")
    post cart_checkout_path(@cart), params: { slot_id: @slot.id }
    assert_redirected_to new_cart_checkout_path(@cart)
    assert_equal I18n.t("checkout.unavailable"), flash[:alert]
  end

  test "all review pages must be visited without placing the signed summary in the URL" do
    ActsAsTenant.with_tenant(@shop) do
      20.times do |index|
        product = Product.create!(name: "Article #{index}", unit_code: "piece", minimum_quantity: 1, quantity_step: 1, published: true)
        product.price_rules.create!(shop: @shop, created_by: @seller, price_cents: 100)
        @cart.cart_items.create!(product: product, quantity: 1)
      end
    end
    post cart_checkout_path(@cart), params: { slot_id: @slot.id }
    assert_response :success
    assert_includes response.body, I18n.t("checkout.review_all_pages")
    assert_select "input[name=accepted_token]", count: 0
    token = css_select('input[name="review_token"]').sole["value"]
    assert_select "form[action=?][method=post]", cart_checkout_path(@cart)
    post orders_path, params: { cart_id: @cart.id, accepted_token: token }
    assert_redirected_to new_cart_checkout_path(@cart)
    assert_equal I18n.t("checkout.invalid_confirmation"), flash[:alert]

    post cart_checkout_path(@cart), params: { slot_id: @slot.id, review_token: token, page: 2 }
    assert_response :success
    assert_select "input[name=accepted_token][value=?]", token
    assert_select "a[href*=?]", token, count: 0
    assert_includes response.body, I18n.t("checkout.review_page", page: 2, pages: 2)

    post cart_checkout_path(@cart), params: { slot_id: @slot.id, review_token: token, page: "9999999" }
    assert_redirected_to new_cart_checkout_path(@cart)
    assert_equal I18n.t("checkout.invalid_confirmation"), flash[:alert]

    sign_in_as(@seller)
    ActsAsTenant.with_tenant(@shop) do
      ProductPricing.replace_rules!(product: @product, actor: @seller, values: { "base" => "3.00" })
    end
    sign_in_as(@buyer)
    post cart_checkout_path(@cart), params: { slot_id: @slot.id, review_token: token, page: 1 }
    assert_redirected_to new_cart_checkout_path(@cart)
    assert_equal I18n.t("checkout.changed"), flash[:alert]
    assert_empty ActsAsTenant.with_tenant(@shop) { Order.all.to_a }
  end
end
