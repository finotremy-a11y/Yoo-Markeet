require "test_helper"
require_relative "../../test_helpers/shop_media_test_helper"

class Seller::ShopMediaControllerTest < ActionDispatch::IntegrationTest
  include ShopMediaTestHelper

  setup do
    Current.reset
    @shop = create_media_shop(users(:one))
    @other_shop = create_media_shop(users(:two))
    sign_in_as(users(:one))
  end

  teardown { Current.reset }

  test "seller can upload, cannot preview pending media, and can delete it" do
    upload = Rack::Test::UploadedFile.new(StringIO.new(ShopMediaTestHelper::PNG), "image/png", true, original_filename: "image.png")
    post seller_shop_media_path(format: :json), params: { kind: "logo", file: upload, alt_text: "Logo de la ferme" }
    assert_response :accepted
    id = response.parsed_body.fetch("id")
    get seller_shop_medium_path(id)
    assert_response :forbidden
    ActsAsTenant.with_tenant(@shop) { ShopMedia.find(id).update!(scan_status: "clean") }
    get seller_shop_medium_path(id)
    assert_response :success
    delete seller_shop_medium_path(id, format: :json)
    assert_response :no_content
    ActsAsTenant.with_tenant(@shop) { assert_not ShopMedia.exists?(id) }
  end

  test "seller cannot read or delete another tenant's media or attach its product" do
    media = create_test_media(shop: @other_shop, status: "clean")
    product = ActsAsTenant.with_tenant(@other_shop) { Product.create!(name: "Autre") }
    get seller_shop_medium_path(media)
    assert_response :not_found
    delete seller_shop_medium_path(media)
    assert_response :not_found
    post seller_shop_media_path, params: { kind: "product_image", product_id: product.id }
    assert_response :not_found
  end

  test "closed shop cannot upload or preview its private media" do
    media = create_test_media(shop: @shop, status: "clean")
    @shop.update!(closed_at: Time.current)
    get seller_shop_medium_path(media)
    assert_response :not_found
    post seller_shop_media_path, params: { kind: "logo" }
    assert_response :forbidden
  end
end
