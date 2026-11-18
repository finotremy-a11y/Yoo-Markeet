require "application_system_test_case"
require_relative "../support/group_order_test_setup"

class CommunicationsSystemTest < ApplicationSystemTestCase
  include GroupOrderTestSetup

  setup do
    build_group_order_scenario
    Current.reset
    ActsAsTenant.current_tenant = nil
    page.driver.browser.manage.window.resize_to(375, 812)
  end

  teardown do
    page.driver.browser.manage.window.resize_to(1400, 1400)
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "a seller confirms a group announcement and members can read it with every optional alert disabled" do
    sign_in(@seller)
    click_link I18n.t("communications.title"), exact: true
    click_link I18n.t("communications.new")
    check @group.name
    fill_in I18n.t("communications.subject"), with: "Information du groupe"
    fill_in I18n.t("communications.body"), with: "Le point de rendez-vous reste ouvert."
    click_button I18n.t("communications.save_draft")
    assert_text I18n.t("communications.draft_created")
    click_link I18n.t("communications.preview"), exact: true
    assert_text "Information du groupe"
    assert_text @group.name
    assert_text I18n.t("communications.channel_count",
      channel: I18n.t("notification_preferences.channels.email"), count: 0)
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
    click_button I18n.t("communications.confirm")
    assert_text I18n.t("communications.confirmed")
    click_button I18n.t("navigation.sign_out")
    assert_button "Se connecter"
    sign_in(@member)
    conversation = Conversation.find_by!(group_id: @group.id)
    visit conversation_path(conversation)
    assert_text "Le point de rendez-vous reste ouvert."
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
  end

  test "a platform administrator selects and confirms the current shop audience on mobile" do
    enable_app_alerts(@seller)
    enable_app_alerts(@member)
    enable_app_alerts(@buyer)
    admin = users(:two)
    recovery_code = authenticate_and_promote_admin(admin)
    sign_in_admin(admin, recovery_code)
    visit new_communication_path(scope_kind: "platform")

    select I18n.t("communications.target_kinds.platform_shop_accounts"), from: I18n.t("communications.target_kind")
    assert_no_field "communication_target_ids"
    assert_field I18n.t("communications.target_shop")
    select @shop.name, from: I18n.t("communications.target_shop")
    fill_in I18n.t("communications.subject"), with: "Information pour les comptes liés"
    fill_in I18n.t("communications.body"), with: "La sélection est limitée aux relations actuelles."
    invalid_fields = page.evaluate_script(<<~JS)
      Array.from(document.querySelector("form[data-controller='communication-targets']").elements)
        .filter(field => !field.checkValidity())
        .map(field => [field.name, field.validationMessage])
    JS
    assert_empty invalid_fields
    page.execute_script("document.querySelector(\"form[data-controller='communication-targets']\").requestSubmit()")
    assert_text I18n.t("communications.draft_created")
    communication = Communication.order(:id).last
    assert_link I18n.t("communications.preview"), href: preview_communication_path(communication)
    visit preview_communication_path(communication)
    assert_text I18n.t("communications.platform_shop_accounts_audience", shop: @shop.name)
    assert_text I18n.t("communications.platform_audience_count", count: 3)
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
    assert_button I18n.t("communications.confirm")
    page.execute_script("document.querySelector(\"form[action$='/confirm']\").requestSubmit()")
    assert_text I18n.t("communications.confirmed")

    communication = Communication.order(:id).last
    expected_ids = [ @buyer.id, @member.id, @seller.id ].sort
    assert_equal expected_ids, communication.communication_targets.pluck(:user_id).sort
    assert_equal expected_ids, communication.communication_recipients.pluck(:user_id).uniq.sort
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

  private
    def enable_app_alerts(user)
      previous = Current.session
      Current.session = user.sessions.create!
      NotificationPreferences.update!(actor: user, category: "shop_news", channel: "app", enabled: true)
    ensure
      Current.session = previous
    end

    def authenticate_and_promote_admin(admin)
      admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "test-key", name: "Clé de test")
      recovery_code = MfaRecoveryCode.generate_for!(user: admin).first
      PlatformAdminPromotion.call(user: admin)
      recovery_code
    end

    def sign_in_admin(admin, recovery_code)
      visit new_session_path
      fill_in "Adresse e-mail", with: admin.email_address
      fill_in "Mot de passe", with: "password"
      click_button "Se connecter"
      assert_current_path new_platform_mfa_session_path
      page.execute_script(<<~JS, recovery_code)
        const field = document.querySelector("#recovery_code");
        field.value = arguments[0];
        field.dispatchEvent(new Event("input", { bubbles: true }));
        field.dispatchEvent(new Event("change", { bubbles: true }));
      JS
      assert_field "recovery_code", with: recovery_code
      page.execute_script("document.querySelector('#recovery_code').form.requestSubmit()")
      assert_current_path root_path, wait: 10
      assert_button I18n.t("navigation.sign_out")
    end

    def sign_in(user)
      visit new_session_path
      fill_in "Adresse e-mail", with: user.email_address
      fill_in "Mot de passe", with: "password"
      click_button "Se connecter"
      assert_button I18n.t("navigation.sign_out")
    end
end
