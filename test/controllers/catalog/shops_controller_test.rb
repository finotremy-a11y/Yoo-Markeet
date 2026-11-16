require "test_helper"

class Catalog::ShopsControllerTest < ActionDispatch::IntegrationTest
  setup do
    seller = users(:one)
    application = SellerApplication.create!(user: seller, status: "accepted")
    seller.update!(seller: true)
    @shop = Shop.create!(user: seller, seller_application: application, name: "Ferme", city: "Albi", contact_email: "ferme@example.com")
    ActsAsTenant.with_tenant(@shop) do
      @product = Product.create!(name: "Pomme", published: true)
      Product.create!(name: "Secret", published: false)
    end
  end

  test "a shop with a visible product is public without exposing drafts" do
    get catalog_shops_path, params: { q: "Albi" }
    assert_response :success
    assert_select "h2", text: "Ferme"
    get catalog_shop_path(@shop)
    assert_response :success
    assert_select "h3", text: "Pomme"
    assert_no_match "Secret", response.body
    assert_match "ferme@example.com", response.body
  end

  test "shops without a visible product and closed shops are not public" do
    ActsAsTenant.with_tenant(@shop) { @product.update!(moderation_status: "suspended") }
    get catalog_shops_path
    assert_response :success
    assert_select "article", count: 0
    get catalog_shop_path(@shop)
    assert_response :not_found

    ActsAsTenant.with_tenant(@shop) { @product.update!(moderation_status: "none") }
    @shop.update!(closed_at: Time.current)
    get catalog_shop_path(@shop)
    assert_response :not_found
  end
end
