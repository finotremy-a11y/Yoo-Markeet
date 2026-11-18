require "application_system_test_case"

class PhoneContactsSystemTest < ApplicationSystemTestCase
  setup do
    @user = User.create!(email_address: "phone-mobile@example.com", password: "password", email_verified_at: Time.current)
    page.driver.browser.manage.window.resize_to(375, 812)
  end

  teardown do
    page.driver.browser.manage.window.resize_to(1400, 1400)
    Current.reset
  end

  test "mobile phone preparation never offers a verification or SMS activation" do
    visit new_session_path
    fill_in "Adresse e-mail", with: @user.email_address
    fill_in "Mot de passe", with: "password"
    click_button "Se connecter"
    assert_button I18n.t("navigation.sign_out")
    visit notification_preferences_path
    click_link I18n.t("phone_contacts.title")
    assert_text I18n.t("phone_contacts.unavailable")
    fill_in I18n.t("phone_contacts.number"), with: "+33612345678"
    click_button I18n.t("phone_contacts.save")
    assert_text I18n.t("phone_contacts.updated")
    assert_text "•••• 5678"
    assert_no_text "+33612345678"
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
    assert_nil UserPhoneContact.find_by!(user: @user).verified_at
  end
end
