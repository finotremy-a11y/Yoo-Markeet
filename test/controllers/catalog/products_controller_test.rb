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

  test "stable category links survive renaming and archival without matching historical text" do
    category = ProductCategory.create!(name: "Référence")
    ActsAsTenant.with_tenant(@shop) { @visible.update!(product_category: category) }
    category.update!(name: "Nouveau classement", archived_at: Time.current)

    get catalog_products_path, params: { category_id: category.id }
    assert_response :success
    assert_select "article", count: 1
    assert_select "article p", text: "Nouveau classement"
    assert_select "option[selected][value='#{category.id}']", text: "Nouveau classement"
    get catalog_product_path(@visible)
    assert_select "dd", text: "Nouveau classement"
    get catalog_shop_path(@shop)
    assert_select "article p", text: "Nouveau classement"

    replacement = ProductCategory.create!(name: "Autre classement")
    ActsAsTenant.with_tenant(@shop) { @visible.update!(product_category: replacement) }
    get catalog_products_path, params: { category_id: category.id }
    assert_select "article", count: 0
    get catalog_products_path, params: { category_id: replacement.id }
    assert_select "article", count: 1
    assert_select "article p", text: replacement.name

    get catalog_products_path, params: { category: "Légumes" }
    assert_response :success
    assert_select "article", count: 0
    assert_select "input[type=hidden][name=category][value='Légumes']"
    assert_select "a[href='#{catalog_products_path}']", text: I18n.t("catalog.clear_category")
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "Légumes", @visible.reload.category
      @visible.update!(product_category: nil)
    end
    get catalog_products_path, params: { category: "Légumes" }
    assert_select "article", count: 1
  end

  test "stable filters combine with search and pagination without exposing hidden products" do
    category = ProductCategory.create!(name: "Fruits")
    private_category = ProductCategory.create!(name: "Classement confidentiel")
    ActsAsTenant.with_tenant(@shop) do
      @private.update!(product_category: private_category)
      @suspended.update!(product_category: category)
      21.times do |index|
        Product.create!(name: format("Pomme %02d", index), product_category: category, published: true)
      end
    end
    get catalog_products_path, params: { q: "Pomme", category_id: category.id }
    assert_response :success
    assert_select "article", count: 20
    assert_select "option", text: private_category.name, count: 0
    assert_select "nav a[href]" do |links|
      assert links.any? { |link| URI.decode_www_form(URI.parse(link["href"]).query.to_s).to_h.slice("q", "category_id", "page") ==
        { "q" => "Pomme", "category_id" => category.id.to_s, "page" => "2" } }
    end
    get catalog_products_path, params: { q: "Pomme", category_id: category.id, page: 2 }
    assert_select "article", count: 1
    [ private_category.id, 9_223_372_036_854_775_807 ].each do |id|
      get catalog_products_path, params: { category_id: id }
      assert_response :success
      assert_select "article", count: 0
      assert_select "[role=status]", text: I18n.t("catalog.no_products")
      assert_no_match private_category.name, response.body
    end
    @shop.update!(closed_at: Time.current)
    get catalog_products_path, params: { category_id: category.id }
    assert_select "article", count: 0
    assert_select "option[value='#{category.id}']", count: 0
  end

  test "malformed and conflicting filters are rejected rather than broadening the results" do
    invalid_filters = [
      { category_id: "1abc" }, { category_id: "0" }, { category_id: "-1" },
      { category_id: "9223372036854775808" }, { category_id: [ "1" ] }, { category_id: { id: "1" } },
      { category_id: "1", category: "Légumes" }, { category: [ "" ] }, { q: { term: "Pomme" } }
    ]
    invalid_filters.each do |filters|
      get catalog_products_path, params: filters
      assert_response :bad_request
    end
    get catalog_products_path, params: { category_id: "", category: "", q: "" }
    assert_response :success
    assert_select "article", count: 1
  end

  test "catalog preloads shops for a multi-shop result page" do
    5.times do |index|
      seller = User.create!(email_address: "farm#{index}@example.com", password_digest: users(:one).password_digest,
        email_verified_at: Time.current, seller: true)
      application = SellerApplication.create!(user: seller, status: "accepted")
      shop = Shop.create!(user: seller, seller_application: application, name: "Ferme #{index}")
      category = ProductCategory.create!(name: "Catégorie #{index}")
      ActsAsTenant.with_tenant(shop) { Product.create!(name: "Produit #{index}", published: true, product_category: category) }
    end

    shop_queries = []
    category_queries = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*_args, payload|
      sql = payload[:sql]
      shop_queries << sql if !payload[:cached] && sql.match?(/(?:FROM|JOIN) "?shops"?/i)
      category_queries << sql if !payload[:cached] && sql.match?(/(?:FROM|JOIN) "?product_categories"?/i)
    end

    get catalog_products_path

    assert_response :success
    assert_select "article", count: 6
    assert_operator shop_queries.length, :<=, 3, shop_queries.join("\n")
    assert_operator category_queries.length, :<=, 2, category_queries.join("\n")
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
  end
end
