require "application_system_test_case"

class ConversationsSystemTest < ApplicationSystemTestCase
  setup do
    @author = User.create!(email_address: "mobile-messages@example.com", password: "password", email_verified_at: Time.current)
    @recipient = User.create!(email_address: "mobile-recipient@example.com", password: "password", email_verified_at: Time.current)
    page.driver.browser.manage.window.resize_to(375, 812)
  end

  teardown do
    page.driver.browser.manage.window.resize_to(1400, 1400)
    Current.reset
  end

  test "mobile direct exchange is readable by its recipient and has no horizontal overflow" do
    visit new_session_path
    fill_in "Adresse e-mail", with: @author.email_address
    fill_in "Mot de passe", with: "password"
    click_button "Se connecter"
    click_link I18n.t("messaging.title"), exact: true
    click_link I18n.t("messaging.new")
    fill_in I18n.t("messaging.subject"), with: "Question personnelle"
    fill_in I18n.t("messaging.recipient"), with: @recipient.email_address
    click_button I18n.t("messaging.start")
    assert_text "Question personnelle"
    fill_in I18n.t("messaging.body"), with: "Bonjour, une question sur les produits."
    click_button I18n.t("messaging.send"), exact: true
    assert_text "Bonjour, une question sur les produits."
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
    click_button I18n.t("navigation.sign_out")
    visit new_session_path
    fill_in "Adresse e-mail", with: @recipient.email_address
    fill_in "Mot de passe", with: "password"
    click_button "Se connecter"
    click_link I18n.t("messaging.title"), exact: true
    click_link "Question personnelle"
    assert_text "Bonjour, une question sur les produits."
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
  end
end
