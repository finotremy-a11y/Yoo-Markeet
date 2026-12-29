require "application_system_test_case"

class CartSystemTest < ApplicationSystemTestCase
  test "a buyer adds and removes an item on mobile" do
    seller = users(:one)
    application = SellerApplication.create!(user: seller, status: "accepted")
    seller.update!(seller: true)
    shop = Shop.create!(user: seller, seller_application: application, name: "Ferme")
    product = ActsAsTenant.with_tenant(shop) do
      product = Product.create!(name: "Pommes", published: true, unit_code: "kg", minimum_quantity: "0.5", quantity_step: "0.25")
      product.price_rules.create!(shop: shop, created_by: seller, price_cents: 299)
      product
    end
    buyer = users(:two)
    page.driver.browser.manage.window.resize_to(375, 812)

    visit new_session_path
    fill_in "Adresse e-mail", with: buyer.email_address
    fill_in "Mot de passe", with: "password"
    click_button "Se connecter"
    assert_text "Se déconnecter"
    visit catalog_product_path(product)
    fill_in "Quantité", with: "0,75"
    click_button "Ajouter au panier"
    assert_text "Panier enregistré."
    assert_text "Pommes"
    assert_field "Quantité", with: "0.75"
    click_button "Retirer"
    assert_text "Votre panier est vide."
    assert_equal 375, page.evaluate_script("window.innerWidth")
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

  test "cart prices update by keyboard and remain readable on mobile and desktop" do
    seller = users(:one)
    seller.update!(seller: true)
    application = SellerApplication.create!(user: seller, status: "accepted")
    shop = Shop.create!(user: seller, seller_application: application, name: "Ferme")
    buyer = users(:two)
    cart = ActsAsTenant.with_tenant(shop) do
      product = Product.create!(name: "Pommes", published: true, unit_code: "kg",
        minimum_quantity: "0.5", quantity_step: "0.25", tax_rate_percent: "5.5", tax_treatment: "taxable")
      product.price_rules.create!(shop:, created_by: seller, price_cents: 200,
        price_basis: "ht", gross_unit_ht_cents: 200)
      ProductInventory.create!(product:, on_hand_quantity: 3)
      cart = Cart.create!(user: buyer)
      cart.cart_items.create!(product:, quantity: "0.75")
      cart
    end
    visit new_session_path
    fill_in "Adresse e-mail", with: buyer.email_address
    fill_in "Mot de passe", with: "password"
    click_button "Se connecter"
    assert_text "Se déconnecter"
    visit cart_path(cart)

    [ 320, 375, 1280 ].each do |width|
      page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride",
        width:, height: 900, deviceScaleFactor: 1, mobile: false)
      assert_equal width, page.evaluate_script("window.innerWidth")
      assert_text I18n.t("cart.subtotal", amount: Money.new(150, "EUR").format, basis: "HT")
      assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
    end

    field = find_field I18n.t("cart.quantity")
    field.click
    field.send_keys([ :control, "a" ], "1")
    field.send_keys(:tab)
    assert_equal I18n.t("cart.update"), page.driver.browser.switch_to.active_element.attribute("value")
    page.driver.browser.switch_to.active_element.send_keys(:enter)
    assert_text I18n.t("cart.subtotal", amount: Money.new(200, "EUR").format, basis: "HT")
    assert_text I18n.t("cart.fees_notice")
  ensure
    page.driver.browser.execute_cdp("Emulation.clearDeviceMetricsOverride")
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end
end
