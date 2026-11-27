require "application_system_test_case"

class SellerShopTest < ApplicationSystemTestCase
  test "an approved seller creates and edits their private shop" do
    page.driver.browser.manage.window.resize_to(375, 812)
    Municipality.create!(code: "81004", name: "Albi", postal_codes: [ "81000" ], latitude: 43.925, longitude: 2.148)
    user = users(:one)
    ProductCategory.create!(name: "Légumes")
    SellerApplication.create!(user: user, status: "accepted")
    user.update!(seller: true)

    visit new_session_path
    fill_in "Adresse e-mail", with: user.email_address
    fill_in "Mot de passe", with: "password"
    click_button "Se connecter"
    assert_current_path root_path
    visit account_path
    click_link "Gérer ma boutique"
    fill_in "Nom de la boutique", with: "Ferme des collines"
    fill_in "Commune", with: "Albi"
    fill_in "Code postal", with: "81000"
    click_button "Enregistrer ma boutique"

    assert_text "Ferme des collines"
    assert_text "Albi"
    click_link "Modifier ma boutique"
    fill_in "Nom de la boutique", with: "Ferme du soleil"
    click_button "Enregistrer ma boutique"
    assert_text "Ferme du soleil"
    click_link "Gérer mes produits"
    click_link "Ajouter un produit"
    fill_in "Nom du produit", with: "Tomates anciennes"
    fill_in "Origine", with: "Albi"
    select "Légumes", from: "Catégorie"
    select "kg", from: "Unité de vente"
    fill_in "Quantité minimale", with: "0.5"
    fill_in "Pas de commande", with: "0.25"
    click_button "Enregistrer le produit"
    assert_text "Tomates anciennes"
    assert_text "Légumes"
    assert_text "Vous pouvez publier directement vos fiches"
    click_button "Publier"
    assert_text "Votre produit est publié"
    visit new_catalog_local_search_path
    assert_no_horizontal_overflow
    fill_in "Commune", with: "Albi"
    fill_in "Code postal (utile si plusieurs communes portent le même nom)", with: "81000"
    click_button "Rechercher"
    assert_no_horizontal_overflow
    assert_text "Ferme du soleil"
    page.driver.browser.execute_cdp("Browser.grantPermissions", permissions: [ "geolocation" ], origin: SYSTEM_TEST_ORIGIN)
    page.driver.browser.execute_cdp("Emulation.setGeolocationOverride", latitude: 43.9251234, longitude: 2.1481234, accuracy: 10)
    click_button "Utiliser ma position"
    assert_field "Commune", with: ""
    assert_text "Ferme du soleil"
    assert_no_text "43.9251234"
    assert_no_text "2.1481234"
    visit catalog_products_path
    assert_no_horizontal_overflow
    click_link "Tomates anciennes"
    assert_no_horizontal_overflow
    assert_text "Ferme du soleil"
    assert_no_text "avis"
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

  private
    def assert_no_horizontal_overflow
      assert page.evaluate_script("document.documentElement.scrollWidth <= document.documentElement.clientWidth")
    end
end
