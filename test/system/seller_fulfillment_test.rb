require "application_system_test_case"

class SellerFulfillmentTest < ApplicationSystemTestCase
  test "a seller configures a point and a slot on mobile" do
    seller = users(:one)
    application = SellerApplication.create!(user: seller, status: "accepted")
    seller.update!(seller: true)
    Shop.create!(user: seller, seller_application: application, name: "Ferme")
    page.driver.browser.manage.window.resize_to(375, 812)

    visit new_session_path
    fill_in "Adresse e-mail", with: seller.email_address
    fill_in "Mot de passe", with: "password"
    click_button "Se connecter"
    assert_text "Se déconnecter"
    visit seller_fulfillment_points_path
    click_link "Ajouter un point"
    fill_in "Nom du point", with: "À la ferme"
    fill_in "Adresse ou description du lieu", with: "La cour"
    fill_in "Frais de remise en centimes", with: "150"
    click_button "Enregistrer"

    assert_text "À la ferme"
    assert_text "heure de Paris"
    {
      "Début" => "2027-01-02T10:00",
      "Fin" => "2027-01-02T11:00",
      "Date limite de commande" => "2027-01-01T10:00"
    }.each do |label, value|
      page.execute_script("arguments[0].value = arguments[1]; arguments[0].dispatchEvent(new Event('input', { bubbles: true }))",
        find_field(label), value)
      assert_field label, with: value
    end
    fill_in "Nombre maximum de commandes", with: "10"
    click_button "Enregistrer"
    assert_text "Nombre maximum de commandes : 10"
    assert_equal 375, page.evaluate_script("window.innerWidth")
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end
end
