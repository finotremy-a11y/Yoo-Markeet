require "application_system_test_case"

class CatalogVisitorMobileTest < ApplicationSystemTestCase
  test "an anonymous visitor can browse and search locally on mobile" do
    page.driver.browser.manage.window.resize_to(375, 812)
    Municipality.create!(code: "81004", name: "Albi", postal_codes: [ "81000" ], latitude: 43.925, longitude: 2.148)
    seller = users(:one)
    application = SellerApplication.create!(user: seller, status: "accepted")
    seller.update!(seller: true)
    shop = Shop.create!(user: seller, seller_application: application, name: "Ferme des visiteurs",
      city: "Albi", postal_code: "81000")
    category = ProductCategory.create!(name: "Fruits")
    ActsAsTenant.with_tenant(shop) do
      Product.create!(name: "Pommes visiteurs", category: "Ancien classement", product_category: category, published: true)
      Product.create!(name: "Autre produit historique", category: "Fruits", published: true)
    end

    visit catalog_products_path
    assert_no_horizontal_overflow
    assert_text "Pommes visiteurs"
    assert_link "Se connecter"
    assert_no_link "Ajouter aux favoris"

    visit catalog_categories_path
    assert_no_horizontal_overflow
    click_link "Fruits", exact: true
    assert_current_path catalog_products_path(category_id: category.id)
    assert_text "Pommes visiteurs"
    assert_no_text "Autre produit historique"
    assert_no_horizontal_overflow
    fill_in "Rechercher un produit ou une boutique", with: "Pommes"
    click_button "Rechercher"
    assert_selector "select#category_id option:checked", text: "Fruits"
    assert_text "Pommes visiteurs"

    click_link "Pommes visiteurs"
    assert_no_horizontal_overflow
    assert_text "Ferme des visiteurs"
    assert_no_text "avis"
    assert_no_button "Signaler"

    visit catalog_categories_path
    click_link "Fruits (ancienne catégorie)", exact: true
    assert_text "Autre produit historique"
    assert_no_text "Pommes visiteurs"
    assert_no_horizontal_overflow
    click_link "Retirer le filtre de catégorie"
    assert_text "Pommes visiteurs"

    visit new_catalog_local_search_path
    assert_no_horizontal_overflow
    fill_in "Commune", with: "Albi"
    fill_in "Code postal (utile si plusieurs communes portent le même nom)", with: "81000"
    click_button "Rechercher"
    assert_no_horizontal_overflow
    assert_text "Ferme des visiteurs"
    assert_no_link "Se déconnecter"

    page.driver.browser.execute_cdp("Browser.grantPermissions", permissions: [ "geolocation" ], origin: SYSTEM_TEST_ORIGIN)
    page.driver.browser.execute_cdp("Emulation.setGeolocationOverride", latitude: 43.9251234, longitude: 2.1481234, accuracy: 10)
    click_button "Utiliser ma position"
    assert_no_horizontal_overflow
    assert_text "Ferme des visiteurs"
    assert_no_text "43.9251234"
    assert_no_text "2.1481234"
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

  private
    def assert_no_horizontal_overflow
      assert page.evaluate_script("document.documentElement.scrollWidth <= document.documentElement.clientWidth")
    end
end
