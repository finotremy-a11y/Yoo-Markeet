require "application_system_test_case"

class SellerDashboardTest < ApplicationSystemTestCase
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

    click_link I18n.t("catalog.title")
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
