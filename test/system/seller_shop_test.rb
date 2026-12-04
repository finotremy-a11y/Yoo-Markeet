require "application_system_test_case"

class SellerShopTest < ApplicationSystemTestCase
  test "an owner generates a private professional customer CSV on mobile" do
    previous_setting = Rails.configuration.x.seller_professional_customer_export_enabled
    Rails.configuration.x.seller_professional_customer_export_enabled = true
    page.driver.browser.manage.window.resize_to(375, 812)
    user = users(:one)
    user.update!(seller: true)
    application = SellerApplication.create!(user: user, status: "accepted")
    shop = Shop.create!(user: user, seller_application: application, name: "Ferme synthétique")
    ActsAsTenant.with_tenant(shop) { ProfessionalCustomer.create!(name: "Cantine synthétique") }
    visit new_session_path
    fill_in "Adresse e-mail", with: user.email_address
    fill_in "Mot de passe", with: "password"
    click_button "Se connecter"
    assert_current_path root_path
    visit seller_professional_customers_path
    click_link "Exporter les clients professionnels en CSV"
    assert_text "Aucun filtre temporel"
    assert_no_horizontal_overflow
    click_button "Générer le fichier"
    assert_text "Export disponible"
    assert_link "Télécharger le CSV"
    assert_no_horizontal_overflow
    export = ActsAsTenant.with_tenant(shop) { SellerProfessionalCustomerExport.sole }
    key = export.file.blob.key
  ensure
    ActiveStorage::Blob.service.delete(key) if key
    Rails.configuration.x.seller_professional_customer_export_enabled = previous_setting
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

  test "an owner generates a private order CSV on mobile" do
    previous_setting = Rails.configuration.x.seller_order_export_enabled
    Rails.configuration.x.seller_order_export_enabled = true
    page.driver.browser.manage.window.resize_to(375, 812)
    user = users(:one)
    application = SellerApplication.create!(user: user, status: "accepted")
    user.update!(seller: true)
    shop = Shop.create!(user: user, seller_application: application, name: "Ferme synthétique")
    visit new_session_path
    fill_in "Adresse e-mail", with: user.email_address
    fill_in "Mot de passe", with: "password"
    click_button "Se connecter"
    assert_current_path root_path
    visit seller_orders_path
    click_link "Exporter les commandes en CSV"
    assert_field "Date de début"
    assert_field "Date de fin"
    assert_no_horizontal_overflow
    click_button "Générer le fichier"
    assert_text "Export disponible"
    assert_link "Télécharger le CSV"
    assert_no_horizontal_overflow
    export = ActsAsTenant.with_tenant(shop) { SellerOrderExport.sole }
    key = export.file.blob.key
  ensure
    ActiveStorage::Blob.service.delete(key) if key
    Rails.configuration.x.seller_order_export_enabled = previous_setting
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

  test "an owner corrects a product code after reauthentication on mobile" do
    previous_setting = Rails.configuration.x.product_code_correction_enabled
    Rails.configuration.x.product_code_correction_enabled = true
    page.driver.browser.manage.window.resize_to(375, 812)
    user = users(:one)
    application = SellerApplication.create!(user: user, status: "accepted")
    user.update!(seller: true)
    shop = Shop.create!(user: user, seller_application: application, name: "Ferme synthétique")
    product = ActsAsTenant.with_tenant(shop) { Product.create!(name: "Pomme synthétique", code: "P01") }
    visit new_session_path
    fill_in "Adresse e-mail", with: user.email_address
    fill_in "Mot de passe", with: "password"
    click_button "Se connecter"
    assert_current_path root_path
    visit edit_seller_product_path(product)
    click_link "Corriger exceptionnellement le code"
    fill_in "Nouveau code", with: "P02"
    fill_in "Motif de la correction", with: "Correction de saisie synthétique"
    assert_no_horizontal_overflow
    click_button "Vérifier avant correction"
    assert_text "Vérifier la correction du code"
    assert_equal "P01", product.reload.code
    assert_no_horizontal_overflow
    fill_in "Mot de passe actuel", with: "password"
    click_button "Confirmer la correction"
    assert_text "Le code a été corrigé"
    assert_text "P02"
    assert_equal "P02", product.reload.code
    assert_no_horizontal_overflow
  ensure
    Rails.configuration.x.product_code_correction_enabled = previous_setting
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

  test "a seller reviews all import pages and confirms on mobile" do
    previous_setting = Rails.configuration.x.product_import_preview_enabled
    Rails.configuration.x.product_import_preview_enabled = true
    page.driver.browser.manage.window.resize_to(375, 812)
    user = users(:one)
    application = SellerApplication.create!(user: user, status: "accepted")
    user.update!(seller: true)
    shop = Shop.create!(user: user, seller_application: application, name: "Ferme")
    ProductCategory.create!(name: "Légumes")

    Tempfile.create([ "synthetic-catalog", ".csv" ]) do |file|
      file.write(CSV.generate(col_sep: ";") do |csv|
        csv << ProductCsvPrevalidator::HEADERS
        21.times { |index| csv << [ "P#{index}", "Produit #{index}", "", "Légumes", "2,50", "kg", "1", "1" ] }
      end)
      file.flush
      visit new_session_path
      fill_in "Adresse e-mail", with: user.email_address
      fill_in "Mot de passe", with: "password"
      click_button "Se connecter"
      assert_current_path root_path
      visit seller_products_path
      find("summary", text: "Aperçu de l’import catalogue").click
      attach_file "preview_file", file.path
      click_button "Prévisualiser le fichier"
      assert_text "Page 1 sur 2"
      assert_no_button "Confirmer l’import entier"
      assert_no_horizontal_overflow
      click_button "Page suivante"
      assert_text "Page 2 sur 2"
      assert_no_horizontal_overflow
      click_button "Confirmer l’import entier"
      assert_text "Produits créés : 21"
      assert_equal 21, ActsAsTenant.with_tenant(shop) { Product.count }
    end
  ensure
    Rails.configuration.x.product_import_preview_enabled = previous_setting
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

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
    fill_in "Code produit facultatif", with: "TOM-001"
    fill_in "Origine", with: "Albi"
    select "Légumes", from: "Catégorie"
    select "kg", from: "Unité de vente"
    fill_in "Quantité minimale", with: "0.5"
    fill_in "Pas de commande", with: "0.25"
    click_button "Enregistrer le produit"
    assert_text "Tomates anciennes"
    assert_text "Légumes"
    assert_text "Vous pouvez publier directement vos fiches"
    click_link "Modifier"
    assert_text "TOM-001"
    assert_no_field "Code produit facultatif"
    assert_no_horizontal_overflow
    visit seller_products_path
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
