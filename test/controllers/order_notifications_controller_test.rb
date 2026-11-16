require "test_helper"

class OrderNotificationsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @previous_support_email = Rails.configuration.x.order_support_email
    @seller = users(:one)
    @buyer = users(:two)
    @other = User.create!(email_address: "other-notification@example.com", password: "password", email_verified_at: Time.current)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @seller.update!(seller: true)
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Ferme")
    Current.session = @seller.sessions.create!
    ActsAsTenant.with_tenant(@shop) do
      product = Product.create!(name: "Pommes", unit_code: "piece", minimum_quantity: 1, quantity_step: 1, published: true)
      ProductPricing.replace_rules!(product: product, actor: @seller, values: { "base" => "2.00" })
      ProductInventory.adjust!(product: product, quantity: 3, movement_type: "receipt", reason: "Réception", actor: @seller)
      point = FulfillmentPoint.create!(name: "Ferme", mode: "pickup", location: "Cour")
      slot = point.fulfillment_slots.create!(shop: @shop, starts_at: 2.days.from_now,
        ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 2)
      cart = Cart.create!(user: @buyer)
      cart.cart_items.create!(product: product, quantity: 1)
      seller_session = Current.session
      Current.session = @buyer.sessions.create!
      preview = OrderSubmission.prepare!(actor: @buyer, cart_id: cart.id, slot_id: slot.id)
      order = OrderSubmission.call(actor: @buyer, accepted_token: preview.fetch(:token))
      OrderNotificationDispatchJob.perform_now
      Current.session = seller_session
      OrderWorkflow.call(order_id: order.id, actor: @seller, action: "refuse",
        reason_code: "other", reason: '<script id="evil">Private reason</script>', idempotency_key: "refuse")
    end
    OrderNotificationDispatchJob.perform_now
    Current.reset
  end

  teardown do
    Rails.configuration.x.order_support_email = @previous_support_email
    Current.reset
  end

  test "only the recipient sees their notifications and the reason is escaped" do
    sign_in_as(@buyer)
    get order_notifications_path
    assert_response :success
    assert_select "h2", I18n.t("order_notifications.refuse.subject")
    assert_includes response.body, "Private reason"
    assert_select "script#evil", count: 0
    assert_select "h2", text: I18n.t("order_notifications.submit.subject"), count: 0

    sign_in_as(@seller)
    get order_notifications_path
    assert_response :success
    assert_select "h2", I18n.t("order_notifications.submit.subject")
    assert_select "h2", text: I18n.t("order_notifications.refuse.subject"), count: 0
    assert_not_includes response.body, "Private reason"

    sign_in_as(@other)
    get order_notifications_path
    assert_response :success
    assert_select "article", count: 0
    assert_includes response.body, I18n.t("order_notifications_list.empty")
  end

  test "unanswered reminders expose the configured support address only to the buyer" do
    Rails.configuration.x.order_support_email = "support@example.com"
    notification = ActsAsTenant.with_tenant(@shop) do
      event = OrderEvent.find_by!(action: "submit")
      OrderNotificationRecorder.call(event: event, kind: "order_unanswered_48")
    end
    sign_in_as(@buyer)
    get order_notifications_path
    assert_select 'a[href="mailto:support@example.com"]', I18n.t("order_notifications_list.contact_support")
    assert_includes notification.message, "support@example.com"
    email = OrderNotificationMailer.notice(notification, [ @buyer.email_address ])
    assert_includes email.body.decoded, "support@example.com"

    sign_in_as(@other)
    get order_notifications_path
    assert_select 'a[href="mailto:support@example.com"]', count: 0

    Rails.configuration.x.order_support_email = nil
    sign_in_as(@buyer)
    get order_notifications_path
    assert_select 'a[href^="mailto:"]', count: 0
    assert_includes response.body, I18n.t("order_notifications.support_unavailable")
    assert_not_includes notification.message, "support@example.com"
  end
end
