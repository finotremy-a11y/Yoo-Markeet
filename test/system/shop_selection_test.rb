require "application_system_test_case"

class ShopSelectionSystemTest < ApplicationSystemTestCase
  setup do
    @owner = users(:one)
    @other_owner = users(:two)
    @shop_a = create_shop(@owner, "Boutique A")
    @shop_b = create_shop(@other_owner, "Boutique B")
    ActsAsTenant.with_tenant(@shop_b) do
      membership = ShopStaffMembership.create!(user: @owner, accepted_at: Time.current)
      membership.permissions.create!(permission: "catalog", granted_by: @other_owner, granted_at: Time.current)
    end
    @product = ActsAsTenant.with_tenant(@shop_a) { Product.create!(name: "Produit privé A") }
    page.driver.browser.manage.window.resize_to(375, 812)
  end

  teardown do
    page.driver.browser.manage.window.resize_to(1400, 1400)
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "a history restoration after a switch in another tab does not restore the old seller form" do
    visit new_session_path
    fill_in "Adresse e-mail", with: @owner.email_address
    fill_in "Mot de passe", with: "password"
    click_button "Se connecter"
    assert_button I18n.t("navigation.sign_out")
    visit shop_selection_path
    find("input[name='shop_selection[shop_id]'][value='#{@shop_a.id}']").send_keys(:space)
    click_button I18n.t("shop_selection.submit")
    assert_text I18n.t("shop_selection.current", name: @shop_a.name)
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
    visit edit_seller_product_path(@product)
    assert_field "product[name]", with: "Produit privé A"

    other_tab = window_opened_by { page.execute_script("window.open('/shop_selection', '_blank')") }
    within_window other_tab do
      find("input[name='shop_selection[shop_id]'][value='#{@shop_b.id}']").send_keys(:space)
      click_button I18n.t("shop_selection.submit")
      assert_text I18n.t("shop_selection.current", name: @shop_b.name)
    end

    click_link I18n.t("catalog.title")
    assert_current_path catalog_products_path
    page.go_back
    assert_current_path edit_seller_product_path(@product)
    assert_no_field "product[name]", with: "Produit privé A"
  end

  private
    def create_shop(owner, name)
      owner.update!(seller: true)
      application = SellerApplication.create!(user: owner, status: "accepted")
      Shop.create!(user: owner, seller_application: application, name:)
    end
end
