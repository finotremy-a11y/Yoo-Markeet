require "application_system_test_case"

class DashboardAccessibilityTest < ApplicationSystemTestCase
  teardown do
    page.driver.browser.execute_cdp("Emulation.clearDeviceMetricsOverride")
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "seller owner and stock collaborator navigate at mobile and desktop widths" do
    owner = users(:one)
    staff = users(:two)
    shop = create_shop(owner)
    membership = ActsAsTenant.with_tenant(shop) do
      ShopStaffMembership.create!(user: staff, accepted_at: Time.current).tap do |record|
        record.permissions.create!(permission: "stock", granted_by: owner, granted_at: Time.current)
      end
    end

    sign_in(owner)
    [ 375, 1280 ].each do |width|
      assert_keyboard_navigation(seller_dashboard_path, seller_product_inventories_path, width) do
        assert_text "Boutique : Ferme accessible"
        assert_selector "[data-dashboard-section=orders]"
        assert_selector "[data-dashboard-section=stock]"
      end
    end
    click_button I18n.t("navigation.sign_out")
    sign_in(staff)
    [ 375, 1280 ].each do |width|
      assert_keyboard_navigation(seller_dashboard_path, seller_product_inventories_path, width) do
        assert_text "Boutique : Ferme accessible"
        assert_selector "[data-dashboard-section=stock]"
        assert_no_selector "[data-dashboard-section=orders]"
      end
    end

    visit seller_dashboard_path
    assert_text "Boutique : Ferme accessible"
    visit catalog_products_path
    Current.session = owner.sessions.create!
    ShopStaffWorkflow.new(actor: owner, shop:).revoke!(membership.id)
    Current.reset
    page.go_back
    assert_current_path shop_selection_path
    assert_no_text "Boutique : Ferme accessible"
  end

  test "group primary and deputy navigate at mobile and desktop widths" do
    shop = create_shop(users(:one))
    primary = users(:two)
    deputy = User.create!(email_address: "dashboard-deputy@example.com", password: "password",
      email_verified_at: Time.current)
    group = ActsAsTenant.with_tenant(shop) do
      Group.create!(name: "Groupe accessible").tap do |record|
        record.group_memberships.create!(user: primary, role: "primary", joined_at: Time.current)
        record.group_memberships.create!(user: deputy, role: "deputy", joined_at: Time.current)
        record.update!(status: "active")
      end
    end

    [ primary, deputy ].each do |user|
      sign_in(user)
      [ 375, 1280 ].each do |width|
        assert_keyboard_navigation(group_dashboard_path(group), group_path(group), width) do
          assert_text "Groupe : Groupe accessible"
        end
      end
      click_button I18n.t("navigation.sign_out")
    end
  end

  test "MFA platform administrator navigates to the motivated queue at mobile and desktop widths" do
    admin = users(:two)
    admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "test-key", name: "Clé")
    recovery_code = MfaRecoveryCode.generate_for!(user: admin).first
    PlatformAdminPromotion.call(user: admin)
    sign_in(admin, mfa: recovery_code)

    [ 375, 1280 ].each do |width|
      assert_keyboard_navigation(admin_dashboard_path, admin_seller_applications_path, width) do
        assert_selector "[data-dashboard-section=seller_applications]"
        assert_no_selector "main form"
      end
      assert_selector "textarea#access_reason"
    end
  end

  test "MFA administrator manages and consults categories on mobile when enabled in test" do
    previous_setting = Rails.configuration.x.product_category_management_enabled
    Rails.configuration.x.product_category_management_enabled = true
    admin = users(:two)
    admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "test-key", name: "Clé")
    recovery_code = MfaRecoveryCode.generate_for!(user: admin).first
    PlatformAdminPromotion.call(user: admin)
    sign_in(admin, mfa: recovery_code)
    page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride",
      width: 375, height: 955, deviceScaleFactor: 1, mobile: false)
    visit admin_dashboard_path
    click_link "Catégories plateforme"
    assert page.evaluate_script("document.documentElement.scrollWidth <= document.documentElement.clientWidth")
    within "form[action='#{admin_product_categories_path}']" do
      fill_in "Nom de la catégorie", with: "Fruits"
      fill_in "Motif", with: "Création fictive"
      click_button "Créer"
    end
    within "article", text: "Fruits" do
      fill_in "Nom de la catégorie", with: "Fruits locaux"
      fill_in "Motif", with: "Précision fictive"
      click_button "Renommer"
    end
    within "article", text: "Fruits locaux" do
      fill_in "Motif de l’archivage", with: "Archivage fictif"
      click_button "Archiver"
    end
    assert_text "Archivée"
    click_link "Journal des catégories"
    assert_no_text "Archivage fictif"
    fill_in "Motif de consultation du journal", with: "Contrôle fictif"
    click_button "Consulter"
    assert_text "Archivage fictif"
    assert page.evaluate_script("document.documentElement.scrollWidth <= document.documentElement.clientWidth")
  ensure
    Rails.configuration.x.product_category_management_enabled = previous_setting
  end

  test "MFA administrator consults assistance with a reason and filters by keyboard on mobile" do
    admin = users(:two)
    admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "test-key", name: "Clé")
    recovery_code = MfaRecoveryCode.generate_for!(user: admin).first
    PlatformAdminPromotion.call(user: admin)
    received = AccountAssistanceRequest.create!(contact_email: "#{"long-contact-" * 8}@example.test")
    closed = AccountAssistanceRequest.create!(contact_email: "closed-assistance@example.test",
      status: "closed", closed_at: Time.current)
    sign_in(admin, mfa: recovery_code)

    [ 375, 1280 ].each do |width|
      assert_keyboard_navigation(admin_dashboard_path, admin_account_assistance_requests_path, width) do
        assert_no_text received.contact_email
        assert_no_text closed.contact_email
      end
      unless page.has_selector?("#status")
        focus_by_keyboard(find("#access_reason").native)
        page.driver.browser.action.send_keys("Consultation fictive sans justificatif", :tab, :enter).perform
      end
      assert_text received.contact_email
      assert_no_text closed.contact_email
      assert page.evaluate_script("document.documentElement.scrollWidth <= document.documentElement.clientWidth")
      focus_by_keyboard(find("#status").native)
      page.driver.browser.action.send_keys(:home, :arrow_down, :tab, :enter).perform
      assert_text closed.contact_email
      assert_no_text received.contact_email
      assert page.evaluate_script("document.documentElement.scrollWidth <= document.documentElement.clientWidth")
    end
    assert PlatformAdminAccessLog.exists?(actor: admin, subject_type: "AccountAssistanceRequest",
      subject_id: received.id.to_s, reason: "Consultation fictive sans justificatif")
  end

  private
    def focus_by_keyboard(target)
      60.times do
        break if page.driver.browser.switch_to.active_element == target

        page.driver.browser.action.send_keys(:tab).perform
      end
      assert_equal target, page.driver.browser.switch_to.active_element
    end

    def create_shop(owner)
      owner.update!(seller: true)
      application = SellerApplication.create!(user: owner, status: "accepted")
      Shop.create!(user: owner, seller_application: application, name: "Ferme accessible")
    end

    def sign_in(user, mfa: nil)
      visit new_session_path
      fill_in "Adresse e-mail", with: user.email_address
      fill_in "Mot de passe", with: "password"
      click_button "Se connecter"
      if mfa
        assert_current_path new_platform_mfa_session_path
        fill_in "recovery_code", with: mfa
        find("#recovery_code").send_keys(:enter)
      end
      assert_button I18n.t("navigation.sign_out")
    end

    def assert_keyboard_navigation(path, destination, width)
      page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride",
        width:, height: 955, deviceScaleFactor: 1, mobile: false)
      visit path
      assert_equal width, page.evaluate_script("window.innerWidth")
      assert_selector "main h1"
      assert page.evaluate_script("document.documentElement.scrollWidth <= document.documentElement.clientWidth")
      yield

      target = find("main a[href='#{destination}']", match: :first).native
      60.times do
        page.driver.browser.action.send_keys(:tab).perform
        break if page.driver.browser.switch_to.active_element == target
      end
      assert_equal target, page.driver.browser.switch_to.active_element, "Keyboard cannot reach #{destination} at #{width}px"
      page.driver.browser.action.send_keys(:enter).perform
      assert_current_path destination
    end
end
