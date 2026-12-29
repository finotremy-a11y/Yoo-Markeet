require "application_system_test_case"

class HomeTest < ApplicationSystemTestCase
  test "guest can open the French sign-in form from the homepage" do
    visit root_path

    assert_selector "html[lang=fr]"
    assert_selector "h1", text: "Le meilleur de nos fermes, près de chez vous."

    within "header nav" do
      click_link "Se connecter"
    end

    assert_current_path new_session_path
    assert_selector "h1", text: "Connexion"
    assert_selector "label", text: "Adresse e-mail"
  end

  test "catalog search is usable by keyboard without horizontal overflow" do
    [ 320, 375, 1280 ].each do |width|
      page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride",
        width:, height: 900, deviceScaleFactor: 1, mobile: false)
      visit root_path

      assert_equal width, page.evaluate_script("window.innerWidth")
      assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
      field = find_field("Rechercher un produit ou une boutique")
      assert page.evaluate_script(<<~JS, field.native), "Search placeholder is clipped"
        (() => {
        const field = arguments[0]
        const style = getComputedStyle(field)
        const context = document.createElement("canvas").getContext("2d")
        context.font = style.font
        return context.measureText(field.placeholder).width +
          parseFloat(style.paddingLeft) + parseFloat(style.paddingRight) + 24 <= field.clientWidth
        })()
      JS
      40.times do
        break if page.evaluate_script("document.activeElement === arguments[0]", field.native)

        page.driver.browser.action.send_keys(:tab).perform
      end
      assert page.evaluate_script("document.activeElement === arguments[0]", field.native), "Search field was not reachable by Tab"
      page.driver.browser.action.send_keys("pomme", :enter).perform
      assert_current_path catalog_products_path, ignore_query: true
      assert_equal "pomme", find_field("Rechercher un produit ou une boutique").value
    end
  ensure
    page.driver.browser.execute_cdp("Emulation.clearDeviceMetricsOverride")
  end

  test "manual proximity search works from the homepage" do
    Municipality.create!(code: "81004", name: "Albi", postal_codes: [ "81000" ], latitude: 43.925, longitude: 2.148)
    seller = users(:one)
    seller.update!(seller: true)
    application = SellerApplication.create!(user: seller, status: "accepted")
    shop = Shop.create!(user: seller, seller_application: application, name: "Ferme d'Albi",
      city: "Albi", postal_code: "81000")
    ActsAsTenant.with_tenant(shop) { Product.create!(name: "Pomme", published: true) }

    page.current_window.resize_to(375, 900)
    visit root_path
    within "section[aria-labelledby=home-nearby]" do
      find_field("Commune").send_keys("Albi", :enter)
    end

    assert_current_path catalog_local_search_path
    assert_selector "h3", text: "Ferme d'Albi"
  end

  test "a signed-in user can add a product to favorites by keyboard" do
    seller = users(:one)
    seller.update!(seller: true)
    application = SellerApplication.create!(user: seller, status: "accepted")
    shop = Shop.create!(user: seller, seller_application: application, name: "Ferme", city: "Albi")
    product = ActsAsTenant.with_tenant(shop) { Product.create!(name: "Pomme", published: true) }

    visit new_session_path
    fill_in "Adresse e-mail", with: users(:two).email_address
    fill_in "Mot de passe", with: "password"
    click_button "Se connecter"
    assert_text users(:two).email_address
    visit root_path

    assert_text "Pomme"
    favorite = find("button[aria-label='Ajouter Pomme aux favoris']")
    80.times do
      break if page.evaluate_script("document.activeElement === arguments[0]", favorite.native)

      page.driver.browser.action.send_keys(:tab).perform
    end
    assert page.evaluate_script("document.activeElement === arguments[0]", favorite.native), "Favorite button was not reachable by Tab"
    page.driver.browser.action.send_keys(:enter).perform
    assert_current_path catalog_product_path(product)
    ActsAsTenant.with_tenant(shop) do
      assert ProductFavorite.exists?(user: users(:two), product: product)
    end
  end

  test "a buyer adds an exact quantity from the homepage on mobile" do
    seller = users(:one)
    seller.update!(seller: true)
    application = SellerApplication.create!(user: seller, status: "accepted")
    shop = Shop.create!(user: seller, seller_application: application, name: "Ferme", city: "Albi")
    product = ActsAsTenant.with_tenant(shop) do
      item = Product.create!(name: "Pommes", published: true, unit_code: "kg", minimum_quantity: "0.5", quantity_step: "0.25")
      item.price_rules.create!(shop: shop, created_by: seller, price_cents: 299)
      item
    end
    page.current_window.resize_to(375, 900)
    visit new_session_path
    fill_in "Adresse e-mail", with: users(:two).email_address
    fill_in "Mot de passe", with: "password"
    click_button "Se connecter"
    assert_text users(:two).email_address
    [ 375, 1280 ].each do |width|
      page.current_window.resize_to(width, 900)
      visit root_path
      assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
      assert_text "Tarif particulier"
      assert_field "Quantité pour Pommes", with: "0.5"
    end
    page.current_window.resize_to(375, 900)
    visit root_path
    quantity = find_field("Quantité pour Pommes")
    80.times do
      break if page.evaluate_script("document.activeElement === arguments[0]", quantity.native)

      page.driver.browser.action.send_keys(:tab).perform
    end
    assert page.evaluate_script("document.activeElement === arguments[0]", quantity.native), "Quantity field was not reachable by Tab"
    quantity.send_keys([ :control, "a" ], "0,75", :tab, :enter)
    assert_text "Panier enregistré."
    assert_field "Quantité", with: "0.75"
    assert_equal BigDecimal("0.75"), ActsAsTenant.with_tenant(shop) { CartItem.find_by!(product: product).quantity }
  end
end
