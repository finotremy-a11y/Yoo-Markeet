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
      StockLowMailer.define_singleton_method(:low_stock) { |_shop_id, _inventory_id, _user_id = nil| failure }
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

  test "a threshold alert reaches the owner and the active stock collaborators of this shop only" do
    stock = member(@shop, "stock@example.com", %w[stock])
    member(@shop, "catalog@example.com", %w[catalog])
    revoked = member(@shop, "revoked@example.com", %w[stock])
    ActsAsTenant.with_tenant(@shop) { revoked.update!(status: "revoked", revoked_at: Time.current, revoked_by: @seller) }
    member(other_shop, "elsewhere@example.com", %w[stock])

    events = cross_threshold
    assert_equal [ @seller, stock.user ].map(&:id).sort, events.map(&:user_id).sort

    assert_emails 2 do
      events.each { StockLowNotificationJob.perform_now(@shop.id, @inventory.id, _1.id) }
    end
    assert_equal [ [ @seller.email_address ], [ "stock@example.com" ] ].sort, ActionMailer::Base.deliveries.last(2).map(&:to).sort
    assert events.all? { _1.reload.email_status == "sent" }
  end

  test "an out of stock alert reaches only the owner and active stock collaborators" do
    stock = member(@shop, "zero-stock@example.com", %w[stock])
    member(@shop, "zero-catalog@example.com", %w[catalog])
    revoked = member(@shop, "zero-revoked@example.com", %w[stock])
    ActsAsTenant.with_tenant(@shop) { revoked.update!(status: "revoked", revoked_at: Time.current, revoked_by: @seller) }
    member(other_shop, "zero-elsewhere@example.com", %w[stock])
    ActsAsTenant.with_tenant(@shop) do
      @inventory.update!(on_hand_quantity: 5)
      @inventory.update!(on_hand_quantity: 0)
    end
    events = ServiceNotificationEvent.where(product_inventory: @inventory, kind: "stock_low").order(:id).to_a
    assert_equal [ @seller.id, stock.user_id ].sort, events.map(&:user_id).sort

    assert_emails 2 do
      events.each { StockLowNotificationJob.perform_now(@shop.id, @inventory.id, _1.id) }
    end
    mails = ActionMailer::Base.deliveries.last(2)
    assert_equal [ [ @seller.email_address ], [ stock.user.email_address ] ].sort, mails.map(&:to).sort
    mails.each { assert_includes _1.body.encoded, "0 kg" }
    assert events.all? { _1.reload.email_status == "sent" }
    assert_no_emails { events.each { StockLowNotificationJob.perform_now(@shop.id, @inventory.id, _1.id) } }
  end

  test "an alert already scheduled is suppressed when the stock right was withdrawn before sending" do
    withdrawn = member(@shop, "withdrawn@example.com", %w[stock catalog])
    revoked = member(@shop, "revoked@example.com", %w[stock])
    events = cross_threshold
    assert_equal 3, events.size

    ActsAsTenant.with_tenant(@shop) do
      withdrawn.permissions.where(permission: "stock").delete_all
      revoked.update!(status: "revoked", revoked_at: Time.current, revoked_by: @seller)
    end

    assert_emails 1 do
      events.each { StockLowNotificationJob.perform_now(@shop.id, @inventory.id, _1.id) }
    end
    assert_equal [ @seller.email_address ], ActionMailer::Base.deliveries.last.to
    statuses = events.to_h { [ _1.user_id, _1.reload.email_status ] }
    assert_equal({ @seller.id => "sent", withdrawn.user_id => "suppressed", revoked.user_id => "suppressed" }, statuses)
  end

  private
    def cross_threshold
      ActsAsTenant.with_tenant(@shop) do
        @inventory.update!(on_hand_quantity: 5)
        @inventory.update!(on_hand_quantity: 1)
      end
      ServiceNotificationEvent.where(product_inventory: @inventory, kind: "stock_low").order(:id).to_a
    end

    def other_shop
      owner = User.create!(email_address: "other-owner@example.com", password: "password-long-enough", email_verified_at: Time.current)
      application = SellerApplication.create!(user: owner, status: "accepted")
      owner.update!(seller: true)
      Shop.create!(user: owner, seller_application: application, name: "Autre ferme")
    end

    def member(shop, email, permissions)
      user = User.create!(email_address: email, password: "password-long-enough", email_verified_at: Time.current)
      ActsAsTenant.with_tenant(shop) do
        ShopStaffMembership.create!(user:, accepted_at: Time.current).tap do |membership|
          permissions.each { membership.permissions.create!(permission: _1, granted_by: shop.user, granted_at: Time.current) }
        end
      end
    end
end
