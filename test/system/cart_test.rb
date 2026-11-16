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
end
