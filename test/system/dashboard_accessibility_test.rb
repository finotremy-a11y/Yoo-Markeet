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

  test "platform navigation reveals keyboard focus and preserves motivated access" do
    admin = users(:two)
    admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "test-key", name: "Clé")
    recovery_code = MfaRecoveryCode.generate_for!(user: admin).first
    PlatformAdminPromotion.call(user: admin)
    sign_in(admin, mfa: recovery_code)

    [ 320, 375, 1280 ].each do |width|
      page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride",
        width:, height: 955, deviceScaleFactor: 1, mobile: false)
      visit admin_dashboard_path
      assert_selector "aside p svg[aria-hidden=true]"
      assert page.evaluate_script("document.documentElement.scrollWidth <= document.documentElement.clientWidth")
      if width == 1280
        assert page.evaluate_script(<<~JS), "Platform header links must remain visually separated"
          (() => {
            const links = [...document.querySelectorAll("main section > header a")];
            return links.length === 3 && links.slice(1).every((link, index) => {
              const previous = links[index].getBoundingClientRect();
              const current = link.getBoundingClientRect();
              return current.top >= previous.bottom || current.left - previous.right >= 12;
            });
          })()
        JS
      end
      navigation = find("main nav[aria-label='#{I18n.t("platform_dashboard.navigation")}']")
      target = navigation.find("a[href='#{admin_seller_applications_path}']")
      focus_by_keyboard(target.native)
      bounds = page.execute_script(<<~JS, target)
        const target = arguments[0].getBoundingClientRect()
        const navigation = arguments[0].closest("nav").getBoundingClientRect()
        return [target.left, target.right, navigation.left, navigation.right]
      JS
      assert bounds[0] >= bounds[2] - 1 && bounds[1] <= bounds[3] + 1, "Navigation bounds: #{bounds.inspect}"
      page.driver.browser.action.send_keys(:enter).perform
      assert_current_path admin_seller_applications_path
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

  test "MFA administrator consults shops and changes filters by keyboard on mobile and desktop" do
    shop = create_shop(users(:one))
    shop.update!(name: "LongSyntheticName" * 11)
    admin = users(:two)
    admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "test-key", name: "Clé")
    recovery_code = MfaRecoveryCode.generate_for!(user: admin).first
    PlatformAdminPromotion.call(user: admin)
    sign_in(admin, mfa: recovery_code)

    [ 375, 1280 ].each do |width|
      assert_keyboard_navigation(admin_dashboard_path, admin_shops_path, width) do
        assert_no_text shop.name
      end
      unless page.has_selector?("#status")
        assert_no_text shop.name
        focus_by_keyboard(find("#access_reason").native)
        page.driver.browser.action.send_keys("Consultation fictive boutiques", :tab, :enter).perform
      end
      assert_text shop.name
      assert page.evaluate_script("document.documentElement.scrollWidth <= document.documentElement.clientWidth")
      focus_by_keyboard(find("#status").native)
      page.driver.browser.action.send_keys(:home, :arrow_down, :tab, :enter).perform
      assert_text I18n.t("admin_shops.empty")
      assert_no_text shop.name
      assert page.evaluate_script("document.documentElement.scrollWidth <= document.documentElement.clientWidth")
      assert_no_selector "main section form[method=post]"
    end
    assert PlatformAdminAccessLog.exists?(actor: admin, subject_type: "Shop",
      subject_id: shop.id.to_s, reason: "Consultation fictive boutiques")

    visit admin_shops_path
    assert_text shop.name
    visit catalog_products_path
    admin.update!(platform_admin: false)
    page.go_back
    assert_text I18n.t("errors.forbidden.title")
    assert_no_selector "[data-admin-shop]"
    assert_no_text shop.name
  end

  test "MFA administrator consults accounts orders and points by keyboard on mobile and desktop" do
    shop = create_shop(users(:one))
    shop.update!(name: "LongSyntheticName" * 11)
    point = ActsAsTenant.with_tenant(shop) do
      FulfillmentPoint.create!(name: "Synthetic point", mode: "pickup", location: "Synthetic location")
    end
    admin = users(:two)
    admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "test-key", name: "Clé")
    recovery_code = MfaRecoveryCode.generate_for!(user: admin).first
    PlatformAdminPromotion.call(user: admin)
    sign_in(admin, mfa: recovery_code)

    [ 375, 1280 ].each do |width|
      [ [ admin_accounts_path, "admin_accounts.open" ],
        [ admin_orders_path, "admin_orders.open" ],
        [ admin_fulfillment_points_path, "admin_fulfillment_points.open" ] ].each do |destination, open_key|
        assert_keyboard_navigation(admin_dashboard_path, destination, width) { assert_no_selector "main form" }
        if page.has_selector?("#access_reason")
          focus_by_keyboard(find("#access_reason").native)
          page.driver.browser.action.send_keys("Consultation fictive", :tab, :enter).perform
        end
        assert_no_button I18n.t(open_key)
        assert_selector "#status"
        assert page.evaluate_script("document.documentElement.scrollWidth <= document.documentElement.clientWidth")
      end
      assert_text point.name
      focus_by_keyboard(find("main a[href='#{admin_fulfillment_point_path(point)}']").native)
      page.driver.browser.action.send_keys(:enter).perform
      assert_current_path admin_fulfillment_point_path(point)
      assert_text "Synthetic location"
      assert page.evaluate_script("document.documentElement.scrollWidth <= document.documentElement.clientWidth")
    end
  end

  test "MFA administrator opens an order detail by keyboard on mobile and desktop" do
    seller = users(:one)
    buyer = users(:two)
    shop = create_shop(seller)
    Current.session = seller.sessions.create!
    order = ActsAsTenant.with_tenant(shop) do
      product = Product.create!(name: "Synthetic keyboard product", unit_code: "piece", minimum_quantity: 1,
        quantity_step: 1, published: true)
      ProductPricing.replace_rules!(product:, actor: seller, values: { "base" => "2.00" })
      ProductInventory.adjust!(product:, quantity: 3, movement_type: "receipt", reason: "Synthetic", actor: seller)
      point = FulfillmentPoint.create!(name: "Synthetic point", mode: "pickup", location: "Synthetic location")
      slot = point.fulfillment_slots.create!(shop:, starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour,
        closes_at: 1.day.from_now, capacity: 2)
      cart = Cart.create!(user: buyer)
      cart.cart_items.create!(product:, quantity: 1)
      Current.session = buyer.sessions.create!
      preview = OrderSubmission.prepare!(actor: buyer, cart_id: cart.id, slot_id: slot.id)
      OrderSubmission.call(actor: buyer, accepted_token: preview.fetch(:token))
    end
    admin = User.create!(email_address: "keyboard-admin@example.test", password: "password",
      email_verified_at: Time.current)
    admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "test-key", name: "Clé")
    recovery_code = MfaRecoveryCode.generate_for!(user: admin).first
    PlatformAdminPromotion.call(user: admin)
    sign_in(admin, mfa: recovery_code)

    [ 375, 1280 ].each do |width|
      assert_keyboard_navigation(admin_dashboard_path, admin_orders_path, width) { assert_no_selector "main form" }
      if page.has_selector?("#access_reason")
        focus_by_keyboard(find("#access_reason").native)
        page.driver.browser.action.send_keys("Consultation fictive", :tab, :enter).perform
      end
      assert_selector "[data-admin-order='#{order.id}']"
      focus_by_keyboard(find("main a[href='#{admin_order_path(order)}']").native)
      page.driver.browser.action.send_keys(:enter).perform
      assert_current_path admin_order_path(order)
      assert_text "Synthetic keyboard product"
      assert page.evaluate_script("document.documentElement.scrollWidth <= document.documentElement.clientWidth")
    end
  end

  test "revoked administrator navigation is refreshed on Turbo back and direct access" do
    admin = users(:one)
    admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "test-key", name: "Synthetic key")
    recovery_code = MfaRecoveryCode.generate_for!(user: admin).first
    PlatformAdminPromotion.call(user: admin)
    sign_in(admin, mfa: recovery_code)
    paths = [ admin_dashboard_path, admin_communication_moderation_events_path, admin_communication_deliveries_path ]
    paths.each do |path|
      admin.update!(platform_admin: true)
      visit root_path
      visit admin_dashboard_path
      paths.each { |link| assert_selector "nav a[href='#{link}']" }
      admin.update!(platform_admin: false)
      paths.each { |link| assert_selector "nav a[href='#{link}']" }
      find("nav a[href='#{path}']").click
      assert_text I18n.t("errors.forbidden.title")
      assert_current_path path
      paths.each { |link| assert_no_selector "nav a[href='#{link}']" }
      page.go_back
      if path == admin_dashboard_path
        assert_current_path root_path
      else
        assert_text I18n.t("errors.forbidden.title")
      end
      paths.each { |link| assert_no_selector "nav a[href='#{link}']" }
      page.refresh
      paths.each { |link| assert_no_selector "nav a[href='#{link}']" }
      visit path
      assert_text I18n.t("errors.forbidden.title")
      page.refresh
      assert_text I18n.t("errors.forbidden.title")
      paths.each { |link| assert_no_selector "nav a[href='#{link}']" }
    end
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
