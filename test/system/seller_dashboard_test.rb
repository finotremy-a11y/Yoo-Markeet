require "application_system_test_case"

class SellerDashboardTest < ApplicationSystemTestCase
  test "seller sidebar works with a keyboard on mobile and desktop" do
    owner = users(:one)
    shop = create_shop(owner, "Ferme A")
    ActsAsTenant.with_tenant(shop) do
      product = Product.create!(name: "Produit fictif", unit_code: "kg", minimum_quantity: "0.001", quantity_step: "0.001")
      ProductInventory.create!(product:, on_hand_quantity: 0, reserved_quantity: 0, allocated_quantity: 0)
      product.price_rules.create!(shop:, created_by: owner, price_cents: 150, customer_type: "professional", minimum_quantity: "2.5")
      point = FulfillmentPoint.create!(name: "Point", mode: "pickup", location: "Lieu fictif")
      slot = point.fulfillment_slots.create!(shop:, starts_at: 2.days.from_now,
        ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 10)
      Order.create!(user: users(:two), fulfillment_slot: slot, status: "submitted", submission_key: SecureRandom.uuid,
        summary_digest: "synthetic", summary: { "test" => "synthetic" },
        fulfillment_confirmation_required: false, subtotal_cents: 200, fee_cents: 0, total_cents: 200)
    end
    visit new_session_path
    fill_in "Adresse e-mail", with: owner.email_address
    fill_in "Mot de passe", with: "password"
    click_button "Se connecter"
    assert_button I18n.t("navigation.sign_out")
    visit shop_selection_path
    find("input[name='shop_selection[shop_id]'][value='#{shop.id}']").send_keys(:space)
    click_button I18n.t("shop_selection.submit")
    visit seller_dashboard_path

    [ 320, 375, 1280 ].each do |width|
      page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride",
        width:, height: 900, deviceScaleFactor: 1, mobile: false)
      assert_equal width, page.evaluate_script("window.innerWidth")
      assert_selector "aside p svg[aria-hidden=true]"
      assert page.evaluate_script("document.documentElement.scrollWidth <= document.documentElement.clientWidth")
      assert_selector "section[aria-labelledby='seller-stock-alerts']", text: /Tarif professionnel par quantité.*1,50.*2\.5 kg/
      within "aside nav" do
        assert_selector "a[aria-current='page'][href='#{seller_dashboard_path}']"
        assert_link I18n.t("seller_dashboard.orders"), href: seller_orders_path
      end
      target = find("aside nav a[href='#{buyer_dashboard_path}']", visible: :all).native
      80.times do
        page.driver.browser.action.send_keys(:tab).perform
        break if page.driver.browser.switch_to.active_element == target
      end
      assert_equal target, page.driver.browser.switch_to.active_element
      if width < 1024
        assert Selenium::WebDriver::Wait.new(timeout: 3).until {
          page.evaluate_script(<<~JS, target)
            (() => {
              const nav = document.querySelector("aside nav").getBoundingClientRect();
              const link = arguments[0].getBoundingClientRect();
              return link.left >= nav.left - 1 && link.right <= nav.right + 1;
            })()
          JS
        }
      end
      page.driver.browser.action.send_keys(:enter).perform
      assert_current_path buyer_dashboard_path
      visit seller_dashboard_path
      region = find("section[aria-labelledby='seller-recent-orders'] [role=region][tabindex='0']").native
      80.times do
        page.driver.browser.action.send_keys(:tab).perform
        break if page.driver.browser.switch_to.active_element == region
      end
      assert_equal region, page.driver.browser.switch_to.active_element, "Keyboard cannot reach the order table at #{width}px"
      if width < 640
        assert page.evaluate_script("arguments[0].scrollWidth > arguments[0].clientWidth", region)
        10.times { page.driver.browser.action.send_keys(:arrow_right).perform }
        assert Selenium::WebDriver::Wait.new(timeout: 3).until { page.evaluate_script("arguments[0].scrollLeft > 0", region) }
      end
      stock_region = find("section[aria-labelledby='seller-stock-alerts'] [role=region][tabindex='0']").native
      80.times do
        page.driver.browser.action.send_keys(:tab).perform
        break if page.driver.browser.switch_to.active_element == stock_region
      end
      assert_equal stock_region, page.driver.browser.switch_to.active_element, "Keyboard cannot reach the stock table at #{width}px"
      if width < 640
        10.times { page.driver.browser.action.send_keys(:arrow_right).perform }
        assert Selenium::WebDriver::Wait.new(timeout: 3).until { page.evaluate_script("arguments[0].scrollLeft > 0", stock_region) }
      end
      visit seller_dashboard_path
    end
  ensure
    page.driver.browser.execute_cdp("Emulation.clearDeviceMetricsOverride")
    page.driver.browser.manage.window.resize_to(1400, 1400)
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "mobile navigation and history restoration use the selected shop" do
    owner = users(:one)
    other_owner = users(:two)
    shop_a = create_shop(owner, "Ferme A")
    shop_b = create_shop(other_owner, "Ferme B")
    ActsAsTenant.with_tenant(shop_b) do
      membership = ShopStaffMembership.create!(user: owner, accepted_at: Time.current)
      membership.permissions.create!(permission: "stock", granted_by: other_owner, granted_at: Time.current)
    end
    page.driver.browser.manage.window.resize_to(375, 812)

    visit new_session_path
    fill_in "Adresse e-mail", with: owner.email_address
    fill_in "Mot de passe", with: "password"
    click_button "Se connecter"
    assert_button I18n.t("navigation.sign_out")
    visit shop_selection_path
    find("input[name='shop_selection[shop_id]'][value='#{shop_a.id}']").send_keys(:space)
    click_button I18n.t("shop_selection.submit")
    click_link I18n.t("seller_dashboard.title")
    assert_text "Boutique : Ferme A"
    assert_selector "[data-dashboard-section=orders]"
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")

    other_tab = window_opened_by { page.execute_script("window.open('/shop_selection', '_blank')") }
    within_window other_tab do
      find("input[name='shop_selection[shop_id]'][value='#{shop_b.id}']").send_keys(:space)
      click_button I18n.t("shop_selection.submit")
      assert_text I18n.t("shop_selection.current", name: shop_b.name)
    end

    within "header" do
      click_link I18n.t("catalog.title")
    end
    assert_current_path catalog_products_path
    page.go_back
    assert_current_path seller_dashboard_path
    assert_text "Boutique : Ferme B"
    assert_no_text "Boutique : Ferme A"
    assert_selector "[data-dashboard-section=stock]"
    assert_no_selector "[data-dashboard-section=orders]"
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  private
    def create_shop(owner, name)
      owner.update!(seller: true)
      application = SellerApplication.create!(user: owner, status: "accepted")
      Shop.create!(user: owner, seller_application: application, name:)
    end
end
