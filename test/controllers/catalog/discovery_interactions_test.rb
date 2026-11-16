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
    post catalog_product_favorite_path(@product)
    assert_redirected_to new_session_path
    post catalog_shop_follow_path(@shop)
    assert_redirected_to new_session_path
  end
end
