require "application_system_test_case"

class GroupDashboardTest < ApplicationSystemTestCase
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
