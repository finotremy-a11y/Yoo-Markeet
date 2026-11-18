require "application_system_test_case"

class CommunicationModerationSystemTest < ApplicationSystemTestCase
  setup do
    @user = User.create!(email_address: "review-mobile@example.com", password: "password", email_verified_at: Time.current)
    @admin = User.create!(email_address: "review-mobile-admin@example.com", password: "password", email_verified_at: Time.current)
    @admin.update_columns(platform_admin: true)
    @admin_session = @admin.sessions.create!(mfa_verified_at: Time.current)
    page.driver.browser.manage.window.resize_to(375, 812)
  end

  teardown do
    page.driver.browser.manage.window.resize_to(1400, 1400)
    Current.reset
  end

  test "a suspended account can request review and exchange with support on mobile without ordinary navigation" do
    Current.session = @admin_session
    event = CommunicationModeration.decide!(actor: @admin, target: @user, action: "suspend_account",
      reason: "Examen du compte requis", access_reason: "Examen de sécurité")
    Current.reset
    visit new_session_path
    fill_in "Adresse e-mail", with: @user.email_address
    fill_in "Mot de passe", with: "password"
    click_button "Se connecter"
    assert_text I18n.t("communication_moderation.restricted")
    assert_no_link I18n.t("catalog.title")
    assert_no_link I18n.t("navigation.groups")
    assert_no_link I18n.t("navigation.account")
    click_link I18n.t("communication_moderation.decision", id: event.id)
    click_button I18n.t("communication_moderation.review")
    assert_text I18n.t("communication_moderation.review_subject", id: event.id)
    fill_in I18n.t("messaging.body"), with: "Je souhaite une révision de cette décision."
    click_button I18n.t("messaging.send"), exact: true
    assert_text "Je souhaite une révision de cette décision."
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
  end
end
