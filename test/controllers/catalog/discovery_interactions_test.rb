require "test_helper"

class Catalog::DiscoveryInteractionsTest < ActionDispatch::IntegrationTest
  setup do
    @seller = users(:one)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @seller.update!(seller: true)
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Ferme")
    @product = ActsAsTenant.with_tenant(@shop) { Product.create!(name: "Pomme", published: true) }
    @buyer = users(:two)
  end

  teardown do
    Current.reset
  end

  test "favorites are private, idempotent and hide products withdrawn from the catalog" do
    sign_in_as(@buyer)
    post catalog_product_favorite_path(@product)
    post catalog_product_favorite_path(@product)
    assert_redirected_to catalog_product_path(@product)
    get catalog_favorites_path
    assert_select "h2", text: "Pomme"
    assert_equal 1, ActsAsTenant.without_tenant { ProductFavorite.where(user: @buyer).count }

    sign_out
    sign_in_as(@seller)
    get catalog_favorites_path
    assert_select "h2", text: "Pomme", count: 0
    delete catalog_product_favorite_path(@product)
    assert_response :not_found

    sign_out
    sign_in_as(@buyer)
    ActsAsTenant.with_tenant(@shop) { @product.update!(published: false) }
    get catalog_favorites_path
    assert_select "h2", text: "Pomme", count: 0
    delete catalog_product_favorite_path(@product)
    assert_redirected_to catalog_favorites_path
  end

  test "following is private and a feed shows only followed visible shops" do
    sign_in_as(@seller)
    post seller_posts_path, params: { shop_post: { body: "Récolte du jour", shop_id: 0 } }
    assert_redirected_to seller_posts_path
    assert_equal @shop.id, ActsAsTenant.with_tenant(@shop) { ShopPost.last.shop_id }

    sign_out
    sign_in_as(@buyer)
    get catalog_feed_index_path
    assert_no_match "Récolte du jour", response.body
    post catalog_shop_follow_path(@shop)
    post catalog_shop_follow_path(@shop)
    assert_equal 1, ActsAsTenant.without_tenant { ShopFollow.where(user: @buyer).count }
    get catalog_feed_index_path
    assert_response :success
    assert_match "Récolte du jour", response.body
    ActsAsTenant.with_tenant(@shop) { @product.update!(moderation_status: "suspended") }
    get catalog_feed_index_path
    assert_no_match "Récolte du jour", response.body
    delete catalog_shop_follow_path(@shop)
    assert_redirected_to catalog_feed_index_path
    assert_equal 0, ActsAsTenant.without_tenant { ShopFollow.where(user: @buyer).count }
  end

  test "an anonymous visitor cannot add favorites or follow a shop" do
    sign_in_as(@buyer)
    post catalog_product_favorite_path(@product)
    post catalog_shop_follow_path(@shop)
    sign_out

    writes = capture_business_writes do
      post catalog_product_favorite_path(@product)
      assert_redirected_to new_session_path
      delete catalog_product_favorite_path(@product)
      assert_redirected_to new_session_path
      post catalog_shop_follow_path(@shop)
      assert_redirected_to new_session_path
      delete catalog_shop_follow_path(@shop)
      assert_redirected_to new_session_path
    end
    assert_empty writes
    assert_equal 1, ActsAsTenant.without_tenant { ProductFavorite.where(user: @buyer, product: @product).count }
    assert_equal 1, ActsAsTenant.without_tenant { ShopFollow.where(user: @buyer, shop: @shop).count }
  end

  test "favorites and followed publications stay isolated across users and shops" do
    _, other_shop, other_product = create_other_shop
    other_buyer = User.create!(email_address: "discovery-buyer@example.test", password: "password",
      email_verified_at: Time.current)
    ActsAsTenant.with_tenant(@shop) { ShopPost.create!(body: "Publication ferme A") }
    ActsAsTenant.with_tenant(other_shop) { ShopPost.create!(body: "Publication ferme B") }

    sign_in_as(@buyer)
    post catalog_product_favorite_path(@product)
    post catalog_shop_follow_path(@shop)
    sign_out
    sign_in_as(other_buyer)
    post catalog_product_favorite_path(other_product)
    post catalog_shop_follow_path(other_shop)
    get catalog_favorites_path
    assert_includes response.body, other_product.name
    assert_not_includes response.body, @product.name
    get catalog_feed_index_path
    assert_includes response.body, "Publication ferme B"
    assert_not_includes response.body, "Publication ferme A"

    favorites = ActsAsTenant.without_tenant { ProductFavorite.order(:id).pluck(:user_id, :shop_id, :product_id) }
    follows = ActsAsTenant.without_tenant { ShopFollow.order(:id).pluck(:user_id, :shop_id) }
    writes = capture_business_writes do
      delete catalog_product_favorite_path(@product)
      assert_response :not_found
      delete catalog_shop_follow_path(@shop)
      assert_response :not_found
    end
    assert_empty writes
    assert_equal favorites, ActsAsTenant.without_tenant { ProductFavorite.order(:id).pluck(:user_id, :shop_id, :product_id) }
    assert_equal follows, ActsAsTenant.without_tenant { ShopFollow.order(:id).pluck(:user_id, :shop_id) }

    sign_out
    sign_in_as(@buyer)
    get catalog_favorites_path
    assert_includes response.body, @product.name
    assert_not_includes response.body, other_product.name
    get catalog_feed_index_path
    assert_includes response.body, "Publication ferme A"
    assert_not_includes response.body, "Publication ferme B"
  end

  test "withdrawn products and closed shops disappear from private lists and public posts" do
    other_owner, other_shop, other_product = create_other_shop
    ActsAsTenant.with_tenant(@shop) { ShopPost.create!(body: "Publication ferme A") }
    ActsAsTenant.with_tenant(other_shop) { ShopPost.create!(body: "Publication ferme B") }
    sign_in_as(@buyer)
    [ @product, other_product ].each { |product| post catalog_product_favorite_path(product) }
    [ @shop, other_shop ].each { |shop| post catalog_shop_follow_path(shop) }
    sign_out

    get catalog_shop_posts_path(@shop)
    assert_response :success
    assert_includes response.body, "Publication ferme A"
    assert_not_includes response.body, "Publication ferme B"
    ActsAsTenant.with_tenant(@shop) { @product.update!(published: false) }
    assert_equal :closed, other_shop.close!(actor: other_owner, password: "password")
    [ @shop, other_shop ].each do |shop|
      get catalog_shop_posts_path(shop)
      assert_response :not_found
    end

    sign_in_as(@buyer)
    get catalog_favorites_path
    assert_response :success
    assert_not_includes response.body, @product.name
    assert_not_includes response.body, other_product.name
    get catalog_feed_index_path
    assert_response :success
    assert_not_includes response.body, "Publication ferme A"
    assert_not_includes response.body, "Publication ferme B"
    writes = capture_business_writes do
      [ @product, other_product ].each do |product|
        post catalog_product_favorite_path(product)
        assert_response :not_found
      end
      [ @shop, other_shop ].each do |shop|
        post catalog_shop_follow_path(shop)
        assert_response :not_found
      end
    end
    assert_empty writes
    assert_equal 2, ActsAsTenant.without_tenant { ProductFavorite.where(user: @buyer).count }
    assert_equal 2, ActsAsTenant.without_tenant { ShopFollow.where(user: @buyer).count }
  end

  test "favorites and publications paginate in order without gaps or duplicates" do
    timestamp = Time.current.change(usec: 0)
    products, posts = ActsAsTenant.with_tenant(@shop) do
      products = []
      posts = []
      21.times do |index|
        product = Product.create!(name: format("Produit %02d", index), published: true)
        products << product
        posts << ShopPost.create!(body: format("Publication %02d", index), created_at: timestamp)
        ProductFavorite.create!(user: @buyer, shop: @shop, product: product, created_at: timestamp)
      end
      ShopFollow.create!(user: @buyer, shop: @shop)
      [ products, posts ]
    end

    sign_in_as(@buyer)
    assert_paginated(catalog_favorites_path, products.reverse.map(&:name), "h2")
    assert_paginated(catalog_feed_index_path, posts.reverse.map(&:body), "p.whitespace-pre-line")
    sign_out
    assert_paginated(catalog_shop_posts_path(@shop), posts.reverse.map(&:body), "p.whitespace-pre-line")
  end

  private
    def create_other_shop
      owner = User.create!(email_address: "discovery-owner@example.test", password: "password",
        email_verified_at: Time.current, seller: true)
      application = SellerApplication.create!(user: owner, status: "accepted")
      shop = Shop.create!(user: owner, seller_application: application, name: "Autre ferme")
      product = ActsAsTenant.with_tenant(shop) { Product.create!(name: "Poire", published: true) }
      [ owner, shop, product ]
    end

    def capture_business_writes
      writes = []
      subscriber = lambda do |_name, _start, _finish, _id, payload|
        sql = payload[:sql].to_s
        writes << sql if sql.match?(/\A\s*(INSERT|UPDATE|DELETE)\b/i) && !sql.match?(/\A\s*UPDATE\s+"sessions"/i)
      end
      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") { yield }
      writes
    end

    def assert_paginated(path, expected, selector)
      rendered = []
      [ 1, 2 ].each do |page|
        get path, params: { page: page }
        assert_response :success
        items = css_select("main article #{selector}").map { |node| node.text.strip }
        assert_equal(page == 1 ? 20 : 1, items.size)
        rendered.concat(items)
        assert_select "nav[aria-label=?]", I18n.t("pagination.label")
      end
      assert_equal expected, rendered
      assert_equal rendered.size, rendered.uniq.size
    end
end
