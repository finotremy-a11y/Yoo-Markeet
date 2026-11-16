require "base64"
require "stringio"

module ShopMediaTestHelper
  PNG = Base64.decode64("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/aN8AAAAASUVORK5CYII=").freeze

  def create_media_shop(user)
    application = SellerApplication.create!(user: user, status: "accepted")
    user.update!(seller: true)
    Shop.create!(user: user, seller_application: application, name: "Ferme")
  end

  def media_upload(bytes: PNG, type: "image/png")
    ActionDispatch::Http::UploadedFile.new(tempfile: StringIO.new(bytes), filename: "image.png", type: type)
  end

  def create_test_media(shop:, kind: "shop_photo", product: nil, status: "pending")
    blob = ActiveStorage::Blob.create_and_upload!(
      io: StringIO.new(PNG), filename: "image.png", content_type: "image/png", identify: false
    )
    ActsAsTenant.with_tenant(shop) do
      ShopMedia.create!(shop: shop, product: product, kind: kind, blob: blob, scan_status: status, alt_text: "Image de test")
    end
  end
end
