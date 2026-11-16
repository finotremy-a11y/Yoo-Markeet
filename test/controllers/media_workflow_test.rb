require "test_helper"
require_relative "../test_helpers/shop_media_test_helper"
require_relative "../test_helpers/fake_clamd_helper"

class MediaWorkflowTest < ActionDispatch::IntegrationTest
  include ShopMediaTestHelper
  include FakeClamdHelper

  test "a seller upload becomes public only after a clean scan" do
    seller = users(:one)
    shop = create_media_shop(seller)
    product = ActsAsTenant.with_tenant(shop) { Product.create!(name: "Pomme", published: true) }
    sign_in_as(seller)
    upload = Rack::Test::UploadedFile.new(StringIO.new(ShopMediaTestHelper::PNG), "image/png", true, original_filename: "pomme.png")
    post seller_shop_media_path, params: { kind: "product_image", product_id: product.id, file: upload, alt_text: "Une pomme rouge" }, headers: { "HTTP_REFERER" => edit_seller_product_url(product) }
    assert_redirected_to edit_seller_product_path(product)
    image = ActsAsTenant.with_tenant(shop) { ShopMedia.last }
    get catalog_product_path(product)
    assert_select "img[src='#{shop_medium_path(image)}']", count: 0
    get shop_medium_path(image)
    assert_response :not_found

    with_clamd_response("stream: OK") { ScanShopMediaJob.perform_now(shop.id, image.id) }
    get catalog_product_path(product)
    assert_select "img[src='#{shop_medium_path(image)}'][alt='Une pomme rouge']", count: 1
    get shop_medium_path(image)
    assert_response :success
    assert_equal "image/png", response.media_type
  ensure
    Current.reset
  end
end
