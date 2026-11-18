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

  test "legacy service email opt-out cannot disable mandatory stock mail or its private app projection" do
    @seller.update!(service_email_notifications: false)

    assert_emails 1 do
      StockLowNotificationJob.perform_now(@shop.id, @inventory.id)
    end
    event = ServiceNotificationEvent.find_by!(user: @seller, kind: "stock_low")
    assert_equal "sent", event.email_status
    assert PersonalNotification.exists?(user: @seller, kind: "stock", service_notification_event: event)
    assert_no_emails { StockLowNotificationJob.perform_now(@shop.id, @inventory.id) }
  end

  test "threshold transitions persist once in the stock transaction and roll back together" do
    ActsAsTenant.with_tenant(@shop) do
      @inventory.update!(on_hand_quantity: 5)
      assert_difference "ServiceNotificationEvent.count", 1 do
        @inventory.update!(on_hand_quantity: 1)
      end
      assert_no_difference "ServiceNotificationEvent.count" do
        @inventory.update!(on_hand_quantity: 2)
      end
      @inventory.update!(on_hand_quantity: 5)
      assert_no_difference [ "ServiceNotificationEvent.count", "PersonalNotification.count" ] do
        ProductInventory.transaction do
          @inventory.update!(on_hand_quantity: 1)
          raise ActiveRecord::Rollback
        end
      end
    end
  end

  test "ambiguous stock transport failures are not resent by dispatch" do
    failure = Object.new
    failure.define_singleton_method(:deliver_now) { raise IOError, "private transport detail" }
    original = StockLowMailer.method(:low_stock)
    begin
      StockLowMailer.define_singleton_method(:low_stock) { |_shop_id, _inventory_id| failure }
      StockLowNotificationJob.perform_now(@shop.id, @inventory.id)
    ensure
      StockLowMailer.define_singleton_method(:low_stock, original)
    end
    event = ServiceNotificationEvent.find_by!(user: @seller, kind: "stock_low")
    assert_equal "unknown", event.email_status
    assert_equal "IOError", event.last_error_code
    assert_no_emails { StockLowNotificationJob.perform_now(@shop.id, @inventory.id, event.id) }
    assert_no_enqueued_jobs(only: StockLowNotificationJob) { ServiceNotificationDispatchJob.perform_now }
  end

  test "legacy identifier-only jobs reuse a newly recorded threshold event" do
    ActsAsTenant.with_tenant(@shop) do
      @inventory.update!(on_hand_quantity: 5)
      @inventory.update!(on_hand_quantity: 1)
    end
    event = ServiceNotificationEvent.find_by!(user: @seller, kind: "stock_low")
    assert_no_difference "ServiceNotificationEvent.count" do
      assert_emails 1 do
        StockLowNotificationJob.perform_now(@shop.id, @inventory.id)
        StockLowNotificationJob.perform_now(@shop.id, @inventory.id, event.id)
      end
    end
  end
end
