require "test_helper"

class Catalog::ProductsControllerTest < ActionDispatch::IntegrationTest
  setup do
    seller = users(:one)
    application = SellerApplication.create!(user: seller, status: "accepted")
    seller.update!(seller: true)
    @shop = Shop.create!(user: seller, seller_application: application, name: "Ferme", city: "Albi", contact_email: "secret@example.com")
    ActsAsTenant.with_tenant(@shop) do
      @visible = Product.create!(name: "Tomates", category: "Légumes", published: true)
      @private = Product.create!(name: "Brouillon secret", published: false)
      @suspended = Product.create!(name: "Produit masqué", published: true)
      @suspended.update!(moderation_status: "suspended")
    end
  end

  test "anonymous visitors see only visible products and no private shop details" do
    get catalog_products_path
    assert_response :success
    assert_select "h2", text: "Tomates"
    assert_no_match "Brouillon secret", response.body
    assert_no_match "Produit masqué", response.body
    assert_no_match "secret@example.com", response.body
    get catalog_product_path(@visible)
    assert_response :success
    get catalog_product_path(@private)
    assert_response :not_found
    get catalog_product_path(@suspended)
    assert_response :not_found
    @shop.update!(closed_at: Time.current)
    get catalog_product_path(@visible)
    assert_response :not_found
  end

  test "catalogue displays the applicable price and exact quantity rules without normalizing legacy text" do
    ActsAsTenant.with_tenant(@shop) do
      @visible.update!(unit: "kg", unit_code: "kg", minimum_quantity: "0.500", quantity_step: "0.250")
      @visible.price_rules.create!(shop: @shop, created_by: @shop.user, price_cents: 299)
    end

    get catalog_product_path(@visible)

    assert_response :success
    assert_select "dd", text: "0.5"
    assert_select "dd", text: "0.25"
    assert_select "dd", text: /2,99/
    assert_select "dd", text: "kg"
  end

  test "search and category filters are parameterized and paginated" do
    ActsAsTenant.with_tenant(@shop) do
      21.times { |index| Product.create!(name: format("Pomme %02d", index), category: "Fruits", published: true) }
    end
    get catalog_products_path, params: { q: "Pomme", category: "Fruits" }
    assert_response :success
    assert_select "article", count: 20
    get catalog_products_path, params: { q: "Pomme", category: "Fruits", page: 2 }
    assert_response :success
    assert_select "article", count: 1
    get catalog_products_path, params: { q: "%" }
    assert_response :success
    assert_select "article", count: 0
    get catalog_products_path, params: { q: "x" * 201 }
    assert_response :bad_request
  end

  test "catalog preloads shops for a multi-shop result page" do
    5.times do |index|
      seller = User.create!(email_address: "farm#{index}@example.com", password_digest: users(:one).password_digest,
        email_verified_at: Time.current, seller: true)
      application = SellerApplication.create!(user: seller, status: "accepted")
      shop = Shop.create!(user: seller, seller_application: application, name: "Ferme #{index}")
      ActsAsTenant.with_tenant(shop) { Product.create!(name: "Produit #{index}", published: true) }
    end

    shop_queries = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*_args, payload|
      sql = payload[:sql]
      shop_queries << sql if !payload[:cached] && sql.match?(/(?:FROM|JOIN) "?shops"?/i)
    end

    get catalog_products_path

    assert_response :success
    assert_select "article", count: 6
    assert_operator shop_queries.length, :<=, 2, shop_queries.join("\n")
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
  end
end
