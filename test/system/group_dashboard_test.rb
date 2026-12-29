require "application_system_test_case"

class GroupDashboardTest < ApplicationSystemTestCase
  test "group navigation is reachable by keyboard on mobile and desktop" do
    seller = users(:one)
    administrator = users(:two)
    seller.update!(seller: true)
    application = SellerApplication.create!(user: seller, status: "accepted")
    shop = Shop.create!(user: seller, seller_application: application, name: "Ferme synthétique")
    group = ActsAsTenant.with_tenant(shop) do
      record = Group.create!(name: "Groupe synthétique")
      record.group_memberships.create!(user: administrator, role: "primary", joined_at: Time.current)
      record.update!(status: "active")
      record
    end
    visit new_session_path
    fill_in "Adresse e-mail", with: administrator.email_address
    fill_in "Mot de passe", with: "password"
    click_button "Se connecter"
    assert_button I18n.t("navigation.sign_out")
    visit group_dashboard_path(group)

    [ 320, 375, 1280 ].each do |width|
      page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride",
        width:, height: 900, deviceScaleFactor: 1, mobile: false)
      assert_equal width, page.evaluate_script("window.innerWidth")
      assert_selector "aside p svg[aria-hidden=true]"
      assert page.evaluate_script("document.documentElement.scrollWidth <= document.documentElement.clientWidth")
      assert_selector "aside nav a[aria-current='page'][href='#{group_dashboard_path(group)}']"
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
      visit group_dashboard_path(group)
    end
  ensure
    page.driver.browser.execute_cdp("Emulation.clearDeviceMetricsOverride")
    page.driver.browser.manage.window.resize_to(1400, 1400)
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "a mobile administrator loses the dashboard after suspension and browser history restoration" do
    seller = users(:one)
    administrator = users(:two)
    seller.update!(seller: true)
    application = SellerApplication.create!(user: seller, status: "accepted")
    shop = Shop.create!(user: seller, seller_application: application, name: "Ferme mobile")
    group = membership = nil
    ActsAsTenant.with_tenant(shop) do
      group = Group.create!(name: "Groupe privé mobile")
      membership = group.group_memberships.create!(user: administrator, role: "primary", joined_at: Time.current)
      group.update!(status: "active")
    end
    page.driver.browser.manage.window.resize_to(375, 812)

    visit new_session_path
    fill_in "Adresse e-mail", with: administrator.email_address
    fill_in "Mot de passe", with: "password"
    click_button "Se connecter"
    assert_button I18n.t("navigation.sign_out")
    visit groups_path
    find_link(I18n.t("group_dashboard.open", name: group.name)).send_keys(:enter)
    assert_current_path group_dashboard_path(group)
    assert_text "Groupe : Groupe privé mobile"
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
    click_link I18n.t("catalog.title")
    assert_current_path catalog_products_path

    ActsAsTenant.with_tenant(shop) { membership.update!(status: "suspended", suspended_at: Time.current) }
    page.go_back
    assert_current_path group_dashboard_path(group)
    assert_no_text "Groupe : Groupe privé mobile"
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
    Current.reset
    ActsAsTenant.current_tenant = nil
  end
end
