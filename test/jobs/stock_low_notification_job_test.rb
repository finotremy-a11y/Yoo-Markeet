require "test_helper"

class StockLowNotificationJobTest < ActiveJob::TestCase
  include ActionMailer::TestHelper

  setup do
    @seller = users(:one)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @seller.update!(seller: true)
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Ferme stock")
    ActsAsTenant.with_tenant(@shop) do
      @product = Product.create!(name: "Farine", unit_code: "kg", minimum_quantity: 1, quantity_step: 1)
      @inventory = ProductInventory.create!(
        shop: @shop, product: @product, on_hand_quantity: 1, low_stock_threshold: 2
      )
    end
  end

  test "a low-stock notification is sent only to the verified shop owner" do
    assert_emails 1 do
      StockLowNotificationJob.perform_now(@shop.id, @inventory.id)
    end
    mail = ActionMailer::Base.deliveries.last
    assert_equal [ @seller.email_address ], mail.to
    assert_includes mail.body.encoded, @product.name
    assert_includes mail.body.encoded, "1 kg"
  end

  test "service email opt-out prevents low-stock notification" do
    @seller.update!(service_email_notifications: false)

    assert_no_emails do
      StockLowNotificationJob.perform_now(@shop.id, @inventory.id)
    end
  end
end
