require "test_helper"

class CartItemsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @seller = users(:one)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @seller.update!(seller: true)
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Ferme")
    @product = ActsAsTenant.with_tenant(@shop) do
      product = Product.create!(name: "Pommes", published: true, unit_code: "kg", minimum_quantity: "0.5", quantity_step: "0.25")
      product.price_rules.create!(shop: @shop, created_by: @seller, price_cents: 299)
      product
    end
    @buyer = users(:two)
    sign_in_as(@buyer)
  end

  test "an unverified user can add, update and remove a private cart item without reserving stock" do
    @buyer.update!(email_verified_at: nil)
    get catalog_product_path(@product)
    assert_response :success
    assert_select "form[action=?]", catalog_product_cart_item_path(@product)
    post catalog_product_cart_item_path(@product), params: { cart_item: { quantity: "0,75", shop_id: 0 } }
    cart, item = ActsAsTenant.with_tenant(@shop) { [ Cart.find_by!(user: @buyer), CartItem.sole ] }
    assert_redirected_to cart_path(cart)
    assert_equal BigDecimal("0.75"), item.quantity
    get cart_path(cart)
    assert_response :success
    assert_select "h2", "Pommes"
    patch cart_cart_item_path(cart, item), params: { cart_item: { quantity: "1" } }
    assert_redirected_to cart_path(cart)
    assert_equal BigDecimal("1"), ActsAsTenant.with_tenant(@shop) { item.reload.quantity }
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { StockReservation.count }
    delete cart_cart_item_path(cart, item)
    assert_redirected_to cart_path(cart)
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { cart.cart_items.count }
  end

  test "invalid quantity and unavailable products are rejected without creating a cart" do
    post catalog_product_cart_item_path(@product), params: { cart_item: { quantity: "0.6" } }
    assert_redirected_to catalog_product_path(@product)
    assert_equal I18n.t("cart.invalid_item"), flash[:alert]
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { Cart.count }
    ActsAsTenant.with_tenant(@shop) { @product.update!(available: false) }
    post catalog_product_cart_item_path(@product), params: { cart_item: { quantity: "1" } }
    assert_redirected_to catalog_product_path(@product)
    assert_equal I18n.t("cart.invalid_item"), flash[:alert]
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { Cart.count }
  end

  test "a repeated addition increases the quantity and invalid updates preserve it" do
    post catalog_product_cart_item_path(@product), params: { cart_item: { quantity: "0.5" } }
    post catalog_product_cart_item_path(@product), params: { cart_item: { quantity: "0.25" } }
    cart, item = ActsAsTenant.with_tenant(@shop) { [ Cart.find_by!(user: @buyer), CartItem.sole ] }
    assert_equal BigDecimal("0.75"), item.quantity
    post catalog_product_cart_item_path(@product), params: { cart_item: { quantity: "0" } }
    assert_redirected_to catalog_product_path(@product)
    assert_equal I18n.t("cart.invalid_item"), flash[:alert]
    assert_equal BigDecimal("0.75"), ActsAsTenant.with_tenant(@shop) { item.reload.quantity }
    patch cart_cart_item_path(cart, item), params: { cart_item: { quantity: "1.2" } }
    assert_redirected_to cart_path(cart)
    assert_equal I18n.t("cart.invalid_item"), flash[:alert]
    assert_equal BigDecimal("0.75"), ActsAsTenant.with_tenant(@shop) { item.reload.quantity }
  end

  test "another user's cart and its items cannot be accessed or changed" do
    cart, item = ActsAsTenant.with_tenant(@shop) do
      cart = Cart.create!(user: @seller)
      [ cart, cart.cart_items.create!(product: @product, quantity: 1) ]
    end
    get carts_path
    assert_response :success
    assert_select "a[href=?]", cart_path(cart), count: 0
    get cart_path(cart)
    assert_response :not_found
    patch cart_cart_item_path(cart, item), params: { cart_item: { quantity: "2" } }
    assert_response :not_found
    delete cart_cart_item_path(cart, item)
    assert_response :not_found
    assert_equal BigDecimal("1"), ActsAsTenant.with_tenant(@shop) { item.reload.quantity }
  end

  test "cart displays only reliable provisional product amounts without assuming fees" do
    cart = ActsAsTenant.with_tenant(@shop) do
      ProductPriceRule.where(product: @product).update_all(superseded_at: Time.current)
      @product.update!(tax_rate_percent: "5.5", tax_treatment: "taxable")
      @product.price_rules.create!(shop: @shop, created_by: @seller, price_cents: 200,
        price_basis: "ht", gross_unit_ht_cents: 200)
      inventory = ProductInventory.create!(product: @product, on_hand_quantity: 1)
      cart = Cart.create!(user: @buyer)
      cart.cart_items.create!(product: @product, quantity: "0.75")
      @inventory = inventory
      cart
    end
    get cart_path(cart)
    assert_response :success
    assert_includes response.body, I18n.t("cart.subtotal", amount: Money.new(150, "EUR").format, basis: "HT")
    assert_includes response.body, I18n.t("cart.fees_notice")
    ActsAsTenant.with_tenant(@shop) { @inventory.update!(on_hand_quantity: "0.5") }
    get cart_path(cart)
    assert_includes response.body, I18n.t("cart.line_status.stock_insufficient")
    assert_includes response.body, I18n.t("cart.subtotal_unavailable")
    assert_not_includes response.body, I18n.t("cart.subtotal", amount: Money.new(150, "EUR").format, basis: "HT")
  end
end
