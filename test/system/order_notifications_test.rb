require "application_system_test_case"

class OrderNotificationsSystemTest < ApplicationSystemTestCase
  test "a seller reads their order notifications on mobile" do
    seller = users(:one)
    buyer = users(:two)
    application = SellerApplication.create!(user: seller, status: "accepted")
    seller.update!(seller: true)
    shop = Shop.create!(user: seller, seller_application: application, name: "Ferme")
    ActsAsTenant.with_tenant(shop) do
      point = FulfillmentPoint.create!(name: "Ferme", mode: "pickup", location: "Cour")
      slot = point.fulfillment_slots.create!(shop: shop, starts_at: 2.days.from_now,
        ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 1)
      order = Order.create!(user: buyer, fulfillment_slot: slot, submission_key: "test",
        summary_digest: "digest", summary: { point: { mode: "pickup" } }, subtotal_cents: 0, fee_cents: 0, total_cents: 0)
      event = order.order_events.create!(shop: shop, actor: buyer, session_id: 1, actor_role: "buyer",
        action: "submit", to_status: "submitted", operation: {})
      OrderNotificationRecorder.call(event: event)
    end
    page.driver.browser.manage.window.resize_to(375, 812)

    visit new_session_path
    fill_in "Adresse e-mail", with: seller.email_address
    fill_in "Mot de passe", with: "password"
    click_button "Se connecter"
    assert_text "Se déconnecter"
    click_link "Notifications de commande"
    assert_text "Nouvelle commande à examiner"
    assert_text "heure de Paris"
    assert_equal 375, page.evaluate_script("window.innerWidth")
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end
end
