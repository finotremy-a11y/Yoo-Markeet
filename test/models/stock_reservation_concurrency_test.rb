require "test_helper"
require "timeout"

class StockReservationConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  test "concurrent reservations cannot sell more stock than is available" do
    seller = users(:one)
    original_seller_status = seller.seller?
    seller.update!(seller: true)
    application = SellerApplication.create!(user: seller, status: "accepted")
    shop = Shop.create!(user: seller, seller_application: application, name: "Stock race")
    session = seller.sessions.create!
    product = ActsAsTenant.with_tenant(shop) do
      Product.create!(name: "Pommes", unit_code: "piece", minimum_quantity: 1, quantity_step: 1, published: true)
    end
    Current.session = session
    ActsAsTenant.with_tenant(shop) do
      ProductPricing.replace_rules!(product: product, actor: seller, values: { "base" => "1.00" })
      ProductInventory.adjust!(product: product, quantity: "5", movement_type: "receipt", reason: "Réception", actor: seller)
    end

    ready = Queue.new
    start = Queue.new
    outcomes = 2.times.map do |index|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          Current.session = Session.find(session.id)
          ActsAsTenant.with_tenant(Shop.find(shop.id)) do
            ready << true
            Timeout.timeout(10) { start.pop }
            StockReservation.reserve!(
              product: Product.find(product.id), quantity: "4",
              idempotency_key: "race-#{index}", actor: User.find(seller.id)
            )
            :reserved
          rescue ActiveRecord::RecordInvalid
            :unavailable
          ensure
            Current.reset
          end
        end
      end
    end

    2.times { Timeout.timeout(10) { ready.pop } }
    2.times { start << true }
    results = outcomes.map { |thread| Timeout.timeout(10) { thread.value } }

    assert_equal [ :reserved, :unavailable ], results.sort_by(&:to_s)
    ActsAsTenant.with_tenant(shop) do
      inventory = product.inventory.reload
      assert_equal BigDecimal("4"), inventory.reserved_quantity
      assert_equal BigDecimal("1"), inventory.available_quantity
      assert_equal 1, inventory.stock_reservations.count
    end
  ensure
    outcomes&.each { |thread| thread.join(5) }
    Current.reset
    ActsAsTenant.without_tenant do
      StockMovement.where(shop_id: shop&.id).delete_all if shop
      StockReservation.where(shop_id: shop&.id).delete_all if shop
      ProductInventory.where(shop_id: shop&.id).delete_all if shop
      ProductPriceRule.where(shop_id: shop&.id).delete_all if shop
      Product.where(shop_id: shop&.id).delete_all if shop
    end
    session&.destroy!
    shop&.delete
    application&.delete
    seller&.update!(seller: original_seller_status) if original_seller_status != nil
  end
end
