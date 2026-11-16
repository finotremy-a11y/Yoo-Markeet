require "application_system_test_case"

# Parcours réel dans Chrome avec un authentificateur virtuel : enrôlement d'une passkey, génération des
# codes, promotion contrôlée puis connexion administrateur avec la passkey.
class PlatformAdminWebauthnTest < ApplicationSystemTestCase
  setup do
    @previous_forgery_protection = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
  end

  teardown do
    ActionController::Base.allow_forgery_protection = @previous_forgery_protection
  end

  test "an administrator enrolls a passkey, gets promoted and signs in with the passkey" do
    user = users(:one)
    visit new_session_path
    add_virtual_authenticator

    fill_in "Adresse e-mail", with: user.email_address
    fill_in "Mot de passe", with: "password"
    click_button "Se connecter"
    assert_current_path root_path

    visit account_path
    fill_in "passkey-current-password", with: "password"
    click_button "Ajouter une clé d’accès"
    assert_selector "form[action^='#{passkeys_path}/']", wait: 10
    assert_equal 1, user.webauthn_credentials.count

    within "form[action='#{mfa_recovery_codes_path}']" do
      fill_in "Mot de passe actuel", with: "password"
      click_button "Générer de nouveaux codes de récupération"
    end
    assert_text "Codes de récupération"
    PlatformAdminPromotion.call(user: user)

    visit account_path
    assert_current_path new_session_path

    fill_in "Adresse e-mail", with: user.email_address
    fill_in "Mot de passe", with: "password"
    click_button "Se connecter"
    assert_current_path new_platform_mfa_session_path

    click_button "Utiliser une clé d’accès"
    assert_current_path account_path, wait: 10
    assert user.sessions.where.not(mfa_verified_at: nil).exists?
  end

  private
    def add_virtual_authenticator
      options = Selenium::WebDriver::VirtualAuthenticatorOptions.new(
        transport: :internal, resident_key: true, user_verification: true, user_verified: true, user_consenting: true
      )
      page.driver.browser.add_virtual_authenticator(options)
    end
end
