require "test_helper"
require_relative "../test_helpers/shop_media_test_helper"
require_relative "../test_helpers/fake_clamd_helper"

class ScanShopMediaJobTest < ActiveJob::TestCase
  include ShopMediaTestHelper
  include FakeClamdHelper

  setup do
    @shop = create_media_shop(users(:one))
  end

  test "clean scan makes only the scanned media available and is idempotent" do
    media = create_test_media(shop: @shop)
    other = create_test_media(shop: @shop)
    with_clamd_response("stream: OK") { ScanShopMediaJob.perform_now(@shop.id, media.id) }
    ActsAsTenant.with_tenant(@shop) do
      assert media.reload.clean?
      assert_equal "pending", other.reload.scan_status
      ScanShopMediaJob.perform_now(@shop.id, media.id)
      assert media.reload.clean?
    end
  end

  test "infected and scanner failures reject and purge bytes and blob" do
    [ "stream: Eicar-Signature FOUND", "invalid response" ].each do |response|
      media = create_test_media(shop: @shop)
      blob = media.blob
      with_clamd_response(response) { ScanShopMediaJob.perform_now(@shop.id, media.id) }
      ActsAsTenant.with_tenant(@shop) do
        assert_equal "rejected", media.reload.scan_status
        assert_nil media.blob
      end
      assert_not ActiveStorage::Blob.exists?(blob.id)
      assert_not blob.service.exist?(blob.key)
    end
  end

  test "unavailable scanner rejects and purges" do
    media = create_test_media(shop: @shop)
    blob = media.blob
    previous_host = ENV.delete("CLAMD_HOST")
    begin
      ScanShopMediaJob.perform_now(@shop.id, media.id)
    ensure
      previous_host ? ENV["CLAMD_HOST"] = previous_host : ENV.delete("CLAMD_HOST")
    end
    ActsAsTenant.with_tenant(@shop) { assert_equal "rejected", media.reload.scan_status }
    assert_not ActiveStorage::Blob.exists?(blob.id)
  end

  test "job cannot scan media belonging to another tenant" do
    other = create_media_shop(users(:two))
    media = create_test_media(shop: other)
    ScanShopMediaJob.perform_now(@shop.id, media.id)
    ActsAsTenant.with_tenant(other) { assert_equal "pending", media.reload.scan_status }
  end
end
