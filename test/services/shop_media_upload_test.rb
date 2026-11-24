require "test_helper"
require_relative "../test_helpers/shop_media_test_helper"

class ShopMediaUploadTest < ActiveSupport::TestCase
  include ShopMediaTestHelper
  include ActiveJob::TestHelper

  setup do
    @seller = users(:one)
    @shop = create_media_shop(@seller)
  end

  test "an obsolete seller context cannot retain an uploaded media or blob" do
    session = @seller.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 2)
    Current.set(session:, shop_context_snapshot: [ session.id, @shop.id, 1 ]) do
      ActsAsTenant.with_tenant(@shop) do
        assert_no_difference [ "ShopMedia.count", "ActiveStorage::Blob.count" ] do
          assert_raises(ShopSelection::StaleContext) do
            ShopMediaUpload.call(shop: @shop, product: nil, kind: "logo", upload: media_upload,
              user: @seller, alt_text: "Logo de la ferme")
          end
        end
      end
    end
  end

  test "an upload is cleaned up if the seller context changes before the media is saved" do
    session = @seller.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 1)
    change_context = lambda do |*arguments|
      sql = arguments.last[:sql]
      session.update!(shop_context_version: 2) if sql.start_with?('INSERT INTO "active_storage_blobs"')
    end
    Current.set(session:, shop_context_snapshot: [ session.id, @shop.id, 1 ]) do
      ActsAsTenant.with_tenant(@shop) do
        assert_no_difference [ "ShopMedia.count", "ActiveStorage::Blob.count" ] do
          ActiveSupport::Notifications.subscribed(change_context, "sql.active_record") do
            assert_raises(ShopSelection::StaleContext) do
              ShopMediaUpload.call(shop: @shop, product: nil, kind: "logo", upload: media_upload,
                user: @seller, alt_text: "Logo de la ferme")
            end
          end
        end
        assert_equal 2, session.reload.shop_context_version
      end
    end
  end

  test "rejects disguised, oversized, empty and non-upload inputs without creating blobs" do
    ActsAsTenant.with_tenant(@shop) do
      [ media_upload(bytes: "not an image"), media_upload(bytes: ""),
        media_upload(bytes: PNG + "x" * ShopMedia::MAX_FILE_SIZE),
        media_upload(type: "image/jpeg"), "signed blob id" ].each do |upload|
        assert_no_difference "ActiveStorage::Blob.count" do
          assert_raises(ShopMediaUpload::InvalidUpload) do
            ShopMediaUpload.call(shop: @shop, product: nil, kind: "logo", upload: upload, user: @seller, alt_text: "Logo de la ferme")
          end
        end
      end
    end
  end

  test "limits pending and clean images and releases the slot after rejection" do
    ActsAsTenant.with_tenant(@shop) do
      first = ShopMediaUpload.call(shop: @shop, product: nil, kind: "logo", upload: media_upload, user: @seller, alt_text: "Logo de la ferme")
      assert_equal "pending", first.scan_status
      assert_enqueued_with(job: ScanShopMediaJob, args: [ @shop.id, first.id ])
      assert_no_difference "ActiveStorage::Blob.count" do
        assert_raises(ShopMediaUpload::LimitReached) do
          ShopMediaUpload.call(shop: @shop, product: nil, kind: "logo", upload: media_upload, user: @seller, alt_text: "Logo de la ferme")
        end
      end
      blob = first.blob
      first.update!(scan_status: "rejected", blob: nil)
      blob.purge
      assert ShopMediaUpload.call(shop: @shop, product: nil, kind: "logo", upload: media_upload, user: @seller, alt_text: "Logo de la ferme").persisted?
    end
  end

  test "an image without an accessible description is rejected before upload" do
    ActsAsTenant.with_tenant(@shop) do
      assert_no_difference "ActiveStorage::Blob.count" do
        assert_raises(ShopMediaUpload::InvalidUpload) do
          ShopMediaUpload.call(shop: @shop, product: nil, kind: "logo", upload: media_upload, user: @seller, alt_text: " ")
        end
      end
    end
  end

  test "rejects another seller and a product from another tenant" do
    other_shop = create_media_shop(users(:two))
    product = ActsAsTenant.with_tenant(other_shop) { Product.create!(name: "Autre") }
    ActsAsTenant.with_tenant(@shop) do
      assert_raises(Pundit::NotAuthorizedError) do
        ShopMediaUpload.call(shop: @shop, product: nil, kind: "logo", upload: media_upload, user: users(:two), alt_text: "Logo de la ferme")
      end
      assert_raises(Pundit::NotAuthorizedError) do
        ShopMediaUpload.call(shop: @shop, product: product, kind: "product_image", upload: media_upload, user: @seller, alt_text: "Photo de produit")
      end
    end
  end

  test "photo quotas are independent for each product and the shop" do
    ActsAsTenant.with_tenant(@shop) do
      first_product = Product.create!(name: "Premier")
      second_product = Product.create!(name: "Second")
      8.times { create_test_media(shop: @shop, kind: "product_image", product: first_product) }
      assert_raises(ShopMediaUpload::LimitReached) do
        ShopMediaUpload.call(shop: @shop, product: first_product, kind: "product_image", upload: media_upload, user: @seller, alt_text: "Photo de produit")
      end
      assert ShopMediaUpload.call(shop: @shop, product: second_product, kind: "product_image", upload: media_upload, user: @seller, alt_text: "Photo de produit").persisted?
      assert ShopMediaUpload.call(shop: @shop, product: nil, kind: "shop_photo", upload: media_upload, user: @seller, alt_text: "Photo de ferme").persisted?
    end
  end
end
