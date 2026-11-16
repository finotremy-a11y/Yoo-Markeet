require "application_system_test_case"
require_relative "../test_helpers/professional_scenario_helper"

class ProfessionalOrdersSystemTest < ApplicationSystemTestCase
  include ProfessionalScenarioHelper

  setup do
    @previous_flag = Rails.configuration.x.order_checkout_enabled
    Rails.configuration.x.order_checkout_enabled = true
    build_professional_scenario
    Current.reset
  end

  teardown do
    Rails.configuration.x.order_checkout_enabled = @previous_flag
    Current.reset
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

  test "seller manages a professional file and buyer chooses historical recipients on mobile" do
    page.driver.browser.manage.window.resize_to(375, 812)
    sign_in(@seller)
    visit shop_path
    click_link "Clients professionnels"
    click_link @customer.name
    assert_text "La fonction d’un contact ne donne aucun accès au compte."
    fill_in "Adresse professionnelle", with: "Cantine — entrée des fournisseurs"
    click_button "Ajouter l’adresse"
    assert_text "Cantine — entrée des fournisseurs"
    fill_in "Adresse vérifiée du compte personnel à habiliter", with: @buyer.email_address
    check "Commander pour cet organisme"
    check "Consulter ses propres bons de livraison"
    click_button "Enregistrer explicitement les permissions"
    assert_text "Informations professionnelles enregistrées."
    click_button "Se déconnecter"

    sign_in(@buyer)
    visit cart_path(@cart)
    click_link "Choisir le contexte particulier ou professionnel"
    click_button @customer.name
    %w[ordering delivery billing].each { |function| choose "recipient_#{function}_#{@contact.id}" }
    click_button "Enregistrer"
    click_link "Choisir une remise"
    click_button "Choisir ce créneau"
    assert_text @customer.name
    assert_text "Destinataire initial"
    assert_text "3,52"
    click_button "Confirmer la commande"
    assert_text "En attente de validation"
    order = ActsAsTenant.with_tenant(@shop) { Order.sole }
    ActsAsTenant.with_tenant(@shop) do
      @contact.update!(name: "Contact remplacé", email_address: "replacement@example.com")
      deliver_professional_order(order)
    end
    Current.reset
    visit order_path(order)
    click_link "Bon de livraison"
    assert_text "BROUILLON — NON ÉMIS"
    assert_text "Destinataire initial"
    assert_no_text "Contact remplacé"
    assert_text "3,52"
    assert_equal false, page.evaluate_script("document.documentElement.scrollWidth > window.innerWidth")
  end

  private
    def sign_in(user)
      visit new_session_path
      fill_in "Adresse e-mail", with: user.email_address
      fill_in "Mot de passe", with: "password"
      click_button "Se connecter"
      assert_text "Se déconnecter"
    end
end
