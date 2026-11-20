require "application_system_test_case"
require_relative "../test_helpers/professional_scenario_helper"
require "pdf/reader"
require "timeout"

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
    page.driver.browser.manage.window.resize_to(375, 955)
    assert_equal 812, page.evaluate_script("window.innerHeight")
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
    %w[ordering delivery billing].each do |function|
      assert_selector "input[type='hidden'][name='professional_context[#{function}_contact_id]'][value='#{@contact.id}']", visible: :all
    end
    click_link "Choisir une remise"
    assert_current_path new_cart_checkout_path(@cart)
    click_button "Choisir ce créneau"
    assert_current_path cart_checkout_path(@cart)
    assert_text I18n.l(@slot.starts_at.in_time_zone("Paris"), format: :short)
    assert_text @customer.name
    assert_text "Destinataire initial"
    assert_text "3,52"
    click_button "Confirmer la commande"
    assert_text "En attente de validation"
    order = ActsAsTenant.with_tenant(@shop) { Order.sole }
    assert_equal @slot.id, order.fulfillment_slot_id
    assert_equal @slot.id, order.summary.fetch("slot_id")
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

  test "seller generates monthly versions and buyer downloads only their permitted PDF on mobile" do
    note = nil
    ActsAsTenant.with_tenant(@shop) do
      order = submit_professional_order
      deliver_professional_order(order)
      note = order.reload.delivery_note
      @access.update!(can_order: false, can_view_deliveries: false, can_view_invoice_drafts: true)
      @contact.update!(name: "Contact remplacé")
    end
    Current.reset
    page.driver.browser.manage.window.resize_to(375, 955)
    assert_equal 812, page.evaluate_script("window.innerHeight")
    sign_in(@seller)
    visit seller_professional_customer_path(@customer)
    assert_no_horizontal_overflow
    click_link "Préparer la facturation mensuelle"
    assert_current_path new_seller_professional_customer_invoice_draft_path(@customer)
    assert_field "note_#{note.id}"
    click_button "Préparer tous les bons disponibles du mois"
    assert_text "En préparation — aucune version générée"
    click_button "Générer une nouvelle version brouillon"
    assert_text "BROUILLON — NON ÉMIS"
    assert_text "Destinataire initial"
    assert_no_text "Contact remplacé"
    draft = ActsAsTenant.with_tenant(@shop) { InvoiceDraft.sole }
    visit invoice_draft_path(draft)
    click_button "Générer une nouvelle version brouillon"
    assert_text "Préparation interne #{draft.id} · version 2"
    assert_text "3,52"
    assert_no_horizontal_overflow
    assert_equal false, page.evaluate_script("document.documentElement.scrollWidth > window.innerWidth")
    click_button "Se déconnecter"

    sign_in(@buyer)
    click_link "Brouillons de facturation"
    assert_current_path invoice_drafts_path
    assert_no_horizontal_overflow
    draft_link = find_link("Préparation interne #{draft.id}", exact: true)
    draft_link.click
    assert_current_path invoice_draft_path(draft)
    assert_no_horizontal_overflow
    assert_no_button "Générer une nouvelle version brouillon"
    click_link "Préparation interne #{draft.id} · version 1"
    assert_text "BROUILLON — NON ÉMIS"
    assert_text "Destinataire initial"
    Dir.mktmpdir("invoice-pdf-", Rails.root.join("tmp")) do |directory|
      page.driver.browser.execute_cdp("Browser.setDownloadBehavior", behavior: "allow", downloadPath: directory)
      click_link "Télécharger le PDF brouillon complet"
      filename = File.join(directory, "brouillon-#{draft.id}-v1.pdf")
      Timeout.timeout(10) { sleep 0.1 until File.exist?(filename) }
      text = PDF::Reader.new(filename).pages.map(&:text).join
      assert_includes text, "BROUILLON — NON ÉMIS"
      assert_includes text, "Destinataire initial"
      assert_includes text, "3,52"
    ensure
      page.driver.browser.execute_cdp("Browser.setDownloadBehavior", behavior: "default")
    end
  end

  private
    def assert_no_horizontal_overflow
      overflow = page.evaluate_script(<<~JS)
        Array.from(document.querySelectorAll("body *")).filter((element) => {
          const rect = element.getBoundingClientRect();
          return rect.width > 0 && (rect.left < -1 || rect.right > window.innerWidth + 1);
        }).slice(0, 10).map((element) => ({
          tag: element.tagName,
          classes: element.className.toString(),
          text: element.textContent.trim().slice(0, 60),
          right: Math.round(element.getBoundingClientRect().right),
          width: Math.round(element.getBoundingClientRect().width)
        }))
      JS
      assert_empty overflow, "Mobile elements overflow the viewport: #{overflow.inspect}"
    end

    def sign_in(user)
      visit new_session_path
      fill_in "Adresse e-mail", with: user.email_address
      fill_in "Mot de passe", with: "password"
      click_button "Se connecter"
      assert_text "Se déconnecter"
      assert_text user.email_address
    end
end
