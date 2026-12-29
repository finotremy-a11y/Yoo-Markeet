require "test_helper"
require_relative "../support/group_order_test_setup"

class CartEstimateTest < ActiveSupport::TestCase
  setup do
    @seller = users(:one)
    @buyer = users(:two)
    @seller.update!(seller: true)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Ferme")
    Current.session = @seller.sessions.create!
    ActsAsTenant.current_tenant = @shop
    @product = Product.create!(name: "Pommes", published: true, unit_code: "kg",
      minimum_quantity: "0.5", quantity_step: "0.25", tax_rate_percent: "5.5", tax_treatment: "taxable")
    ProductPricing.replace_rules!(product: @product, actor: @seller, values: {
      "base" => "2.00", "base_basis" => "ht", "base_gross_ht" => "2.00",
      "individual_quantity" => "1.99", "individual_quantity_minimum_quantity" => "0.75",
      "individual_quantity_basis" => "ht", "individual_quantity_gross_ht" => "1.99"
    })
    @inventory = ProductInventory.create!(product: @product, on_hand_quantity: 3)
    @cart = Cart.create!(user: @buyer)
    @item = @cart.cart_items.create!(product: @product, quantity: "0.75")
    Current.session = @buyer.sessions.create!
  end

  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "uses the quantity tariff and exact line rounding for an HT product subtotal" do
    estimate = estimate_cart
    line = estimate.lines.fetch(@item.id)
    assert_equal [ 199, 149, "ht", :available ],
      [ line.unit_price_cents, line.line_total_cents, line.price_basis, line.status ]
    assert_equal [ 149, "ht", :available ], [ estimate.subtotal_cents, estimate.price_basis, estimate.status ]
  end

  test "does not sum different or unknown fiscal bases" do
    second = Product.create!(name: "Poires", published: true, unit_code: "piece", minimum_quantity: 1,
      quantity_step: 1, tax_rate_percent: "20", tax_treatment: "taxable")
    second.price_rules.create!(shop: @shop, created_by: @seller, price_cents: 240,
      price_basis: "ttc", gross_unit_ht_cents: 200)
    ProductInventory.create!(product: second, on_hand_quantity: 1)
    other_item = @cart.cart_items.create!(product: second, quantity: 1)
    estimate = estimate_cart
    assert_equal :mixed_basis, estimate.status
    assert_nil estimate.subtotal_cents
    assert_equal 240, estimate.lines.fetch(other_item.id).line_total_cents

    ProductPriceRule.where(product: second).update_all(superseded_at: Time.current)
    second.price_rules.create!(shop: @shop, created_by: @seller, price_cents: 240)
    estimate = estimate_cart
    assert_equal :incomplete, estimate.status
    assert_nil estimate.subtotal_cents
    assert_nil estimate.lines.fetch(other_item.id).price_basis
  end

  test "marks changed quantities, unavailable products and unknown or insufficient stock" do
    @inventory.update!(on_hand_quantity: "0.5")
    assert_equal :stock_insufficient, estimate_cart.lines.fetch(@item.id).status
    @inventory.destroy!
    estimate = estimate_cart
    assert_equal :stock_unknown, estimate.lines.fetch(@item.id).status
    assert_nil estimate.subtotal_cents
    @product.update!(available: false)
    estimate = estimate_cart
    assert_equal :unavailable, estimate.lines.fetch(@item.id).status
    assert_nil estimate.lines.fetch(@item.id).unit_price_cents
    @product.update!(available: true)
    Product.where(id: @product.id).update_all(quantity_step: BigDecimal("0.5"))
    assert_equal :quantity_invalid, estimate_cart.lines.fetch(@item.id).status
  end

  test "does not present an unreconstructible TTC line as a reliable subtotal" do
    ProductPriceRule.where(product: @product).update_all(superseded_at: Time.current)
    @product.update!(tax_rate_percent: "20")
    @product.price_rules.create!(shop: @shop, created_by: @seller, price_cents: 6,
      price_basis: "ttc", gross_unit_ht_cents: 5)
    @item.update!(quantity: "0.5")
    estimate = estimate_cart
    assert_equal :price_unavailable, estimate.lines.fetch(@item.id).status
    assert_nil estimate.lines.fetch(@item.id).line_total_cents
    assert_nil estimate.subtotal_cents
  end

  test "incomplete fiscal metadata makes a line non calculable" do
    @product.update!(tax_rate_percent: nil, tax_treatment: nil)
    estimate = estimate_cart
    assert_equal :price_unavailable, estimate.lines.fetch(@item.id).status
    assert_nil estimate.subtotal_cents
  end

  test "retains the estimated quantity and marks a removed visible item as changed" do
    @item.update!(quantity: 1)
    estimate = estimate_cart
    assert_equal BigDecimal("1"), estimate.lines.fetch(@item.id).quantity
    @item.destroy!
    estimate = estimate_cart(visible_ids: [ @item.id ])
    assert_equal :incomplete, estimate.status
    assert_nil estimate.subtotal_cents
    assert_empty estimate.lines
  end

  test "calculates all cart items even when only one page of lines is visible" do
    20.times do |index|
      product = Product.create!(name: "Article #{index}", published: true, unit_code: "piece",
        minimum_quantity: 1, quantity_step: 1, tax_rate_percent: "5.5", tax_treatment: "taxable")
      product.price_rules.create!(shop: @shop, created_by: @seller, price_cents: 100,
        price_basis: "ht", gross_unit_ht_cents: 100)
      ProductInventory.create!(product:, on_hand_quantity: 1)
      @cart.cart_items.create!(product:, quantity: 1)
    end
    estimate = estimate_cart(visible_ids: [ @item.id ])
    assert_equal 2149, estimate.subtotal_cents
    assert_equal [ @item.id ], estimate.lines.keys
    last_product = @cart.cart_items.order(:id).last.product
    ProductPriceRule.where(product: last_product).update_all(superseded_at: Time.current)
    last_product.update!(tax_rate_percent: "20")
    last_product.price_rules.create!(shop: @shop, created_by: @seller, price_cents: 120,
      price_basis: "ttc", gross_unit_ht_cents: 100)
    assert_equal :mixed_basis, estimate_cart(visible_ids: [ @item.id ]).status
  end

  private
    def estimate_cart(visible_ids: @cart.cart_items.pluck(:id))
      CartEstimate.call(cart: @cart, actor: @buyer, items: @cart.cart_items, visible_ids:)
    end
end

class CartEstimateGroupTest < ActiveSupport::TestCase
  include GroupOrderTestSetup

  setup { build_group_order_scenario }
  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "group prices require the current group context and stop after membership is revoked" do
    Current.session = @member_session
    cart = Cart.create!(user: @member)
    item = cart.cart_items.create!(product: @product, quantity: 1)
    cart = GroupCartContext.update!(cart:, actor: @member, delivery_id: @delivery.id)
    estimate = CartEstimate.call(cart:, actor: @member, items: cart.cart_items, visible_ids: [ item.id ])
    assert_equal 120, estimate.lines.fetch(item.id).unit_price_cents
    assert_nil estimate.subtotal_cents

    GroupMembership.where(group: @group, user: @member).update_all(status: "suspended", suspended_at: Time.current)
    estimate = CartEstimate.call(cart:, actor: @member, items: cart.cart_items, visible_ids: [ item.id ])
    assert_equal :context_unavailable, estimate.lines.fetch(item.id).status
    assert_nil estimate.lines.fetch(item.id).unit_price_cents
  end
end
