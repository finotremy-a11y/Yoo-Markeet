require "test_helper"
require_relative "../test_helpers/shop_media_test_helper"

class ShopMediaControllerTest < ActionDispatch::IntegrationTest
  include ShopMediaTestHelper

  setup do
    Current.reset
    @shop = create_media_shop(users(:one))
    @product = ActsAsTenant.with_tenant(@shop) { Product.create!(name: "Tomate", published: true) }
  end

  teardown { Current.reset }

  test "public image requires a clean scan and current product visibility" do
    media = create_test_media(shop: @shop, kind: "product_image", product: @product)
    get shop_medium_path(media)
    assert_response :not_found

    ActsAsTenant.with_tenant(@shop) { media.update!(scan_status: "clean") }
    get shop_medium_path(media)
    assert_response :success
    assert_equal "image/png", response.media_type
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_equal "nosniff", response.headers["X-Content-Type-Options"]
    ActsAsTenant.with_tenant(@shop) { @product.update!(published: false) }
    get shop_medium_path(media)
    assert_response :not_found
    ActsAsTenant.with_tenant(@shop) do
      @product.update!(published: true)
      @product.update!(moderation_status: "suspended")
    end
    get shop_medium_path(media)
    assert_response :not_found
  end

  test "shop images require at least one visible product and an open shop" do
    media = create_test_media(shop: @shop, status: "clean")
    get shop_medium_path(media)
    assert_response :success
    ActsAsTenant.with_tenant(@shop) { @product.update!(published: false) }
    get shop_medium_path(media)
    assert_response :not_found
    ActsAsTenant.with_tenant(@shop) { @product.update!(published: true) }
    @shop.update!(closed_at: Time.current)
    get shop_medium_path(media)
    assert_response :not_found
  end
end
