require "application_system_test_case"

class CommunicationDeliveryPausesSystemTest < ApplicationSystemTestCase
  setup do
    @owner = user("pause-browser-owner")
    @owner.update!(seller: true)
    application = SellerApplication.create!(user: @owner, status: "accepted")
    @shop = Shop.create!(user: @owner, seller_application: application, name: "Pause mobile")
    @author = user("pause-browser-author")
    @recipient = user("pause-browser-recipient")
    ActsAsTenant.with_tenant(@shop) do
      membership = ShopStaffMembership.create!(shop: @shop, user: @author, accepted_at: Time.current)
      membership.permissions.create!(shop: @shop, permission: "communications", granted_by: @owner, granted_at: Time.current)
      @communication = Communication.create!(scope_kind: "shop", shop: @shop, author: @author,
        category: "shop_news", target_kind: "shop_followers", subject: "Information en attente", body: "Test",
        idempotency_key: SecureRandom.uuid)
      @communication.update!(status: "confirmed", confirmed_at: Time.current, confirmed_revision: @communication.revision,
        confirmed_recipients_digest: "a" * 64)
      @communication.communication_recipients.create!(shop_id: @shop.id, user: @recipient, channel: "app",
        confirmed_revision: @communication.revision)
      @shop.with_lock do
        CommunicationDeliveryControl.pause_for!(shop: @shop, author: @author,
          reason: "permission_withdrawn", actor: @owner)
      end
    end
    Current.reset
    page.driver.browser.manage.window.resize_to(375, 812)
  end

  teardown do
    page.driver.browser.manage.window.resize_to(1400, 1400)
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "the owner sees and explicitly resumes a paused campaign on mobile" do
    visit new_session_path
    fill_in "Adresse e-mail", with: @owner.email_address
    fill_in "Mot de passe", with: "password"
    click_button "Se connecter"
    assert_button I18n.t("navigation.sign_out")
    visit shop_path
    click_link I18n.t("communication_delivery_pauses.title")
    assert_text "Information en attente"
    assert_text I18n.t("communication_delivery_pauses.reason.permission_withdrawn")
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
    accept_confirm { click_button I18n.t("communication_delivery_pauses.resume") }
    assert_text I18n.t("communication_delivery_pauses.resumed")
    assert ActsAsTenant.with_tenant(@shop) { CommunicationDeliveryPause.open.where(communication: @communication).none? }
  end

  private
    def user(name)
      User.create!(email_address: "#{name}@example.com", password: "password", email_verified_at: Time.current)
    end
end
