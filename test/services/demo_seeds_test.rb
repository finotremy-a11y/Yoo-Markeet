require "test_helper"
require "stringio"

ENV["DEMO_SEEDS_TEST_LOAD"] = "1"
require Rails.root.join("db/seeds_demo")
ENV.delete("DEMO_SEEDS_TEST_LOAD")

class TestDemoSeeds < DemoSeeds
  def self.verify_environment!
  end
end

class DemoSeedsTest < ActiveSupport::TestCase
  test "refuses to run outside development" do
    error = assert_raises(RuntimeError) { DemoSeeds.run!(output: StringIO.new) }
    assert_match(/réservé au développement/, error.message)
  end

  test "creates coherent demonstration orders and does not change them on a second run" do
    output = StringIO.new
    assert_difference "User.count", 3 do
      assert_difference "Shop.count", 1 do
        TestDemoSeeds.new(output:).run!
      end
    end
    seller = User.find_by!(email_address: DemoSeeds::SELLER_EMAIL)
    buyer = User.find_by!(email_address: DemoSeeds::BUYER_EMAIL)
    shop = seller.shop
    ActsAsTenant.with_tenant(shop) do
      orders = Order.where(user: buyer).order(:id).to_a
      assert_equal %w[accepted preparing], orders.map(&:status)
      assert_equal 5, Product.count
      assert_equal %w[delivery pickup], FulfillmentPoint.order(:mode).pluck(:mode)
      assert_equal 2, FulfillmentSlot.where(active: true).where("closes_at > ?", Time.current).count
      assert orders.all? { |order| order.order_items.all? { |item| item.stock_reservation.status == "allocated" } }
      assert_equal 1, Cart.find_by!(user: buyer).cart_items.count
      assert_equal 0, OrderEvent.where(order_id: orders.map(&:id), notification_recorded_at: nil).count
    end
    assert_match(/#{Regexp.escape(DemoSeeds::SELLER_EMAIL)} : \w{16}/, output.string)
    ActsAsTenant.without_tenant do
      assert_no_difference [ "User.count", "Shop.count", "Order.count" ] do
        TestDemoSeeds.new(output: StringIO.new).run!
      end
    end
  end

  test "refuses existing unrelated accounts without modifying them" do
    user = User.create!(email_address: DemoSeeds::BUYER_EMAIL, password: "unrelated-password")
    assert_no_difference [ "User.count", "Shop.count" ] do
      assert_raises(RuntimeError) { TestDemoSeeds.new(output: StringIO.new).run! }
    end
    assert user.reload.authenticate("unrelated-password")
  end

  test "an archived global category rolls back the complete demonstration" do
    category = ProductCategory.create!(name: "Fruits", archived_at: Time.current)
    assert_no_difference [ "User.count", "Shop.count", "ProductCategory.count" ] do
      assert_raises(RuntimeError) { TestDemoSeeds.new(output: StringIO.new).run! }
    end
    assert category.reload.archived_at?
  end

  test "an existing platform administrator is not replaced" do
    admin = users(:one)
    admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "test-key", name: "Test")
    MfaRecoveryCode.generate_for!(user: admin)
    PlatformAdminPromotion.call(user: admin)
    assert_no_difference [ "User.count", "Shop.count" ] do
      assert_raises(RuntimeError) { TestDemoSeeds.new(output: StringIO.new).run! }
    end
    assert admin.reload.platform_admin?
  end
end
