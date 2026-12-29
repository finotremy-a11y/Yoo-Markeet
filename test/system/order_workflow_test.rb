require "application_system_test_case"

class OrderWorkflowSystemTest < ApplicationSystemTestCase
  setup do
    @previous_checkout_flag = Rails.configuration.x.order_checkout_enabled
    Rails.configuration.x.order_checkout_enabled = true
  end

  teardown do
    Rails.configuration.x.order_checkout_enabled = @previous_checkout_flag
    Current.reset
  end

  test "buyer submits and seller accepts then resolves a cancellation on mobile" do
    seller = users(:one)
    buyer = users(:two)
    seller.update!(seller: true)
    application = SellerApplication.create!(user: seller, status: "accepted")
    shop = Shop.create!(user: seller, seller_application: application, name: "Ferme")
    Current.session = seller.sessions.create!
    cart = ActsAsTenant.with_tenant(shop) do
      product = Product.create!(name: "Pommes", unit_code: "piece", minimum_quantity: 1, quantity_step: 1, published: true)
      ProductPricing.replace_rules!(product: product, actor: seller, values: { "base" => "2.00" })
      ProductInventory.adjust!(product: product, quantity: 3, movement_type: "receipt", reason: "Réception", actor: seller)
      point = FulfillmentPoint.create!(name: "Ferme", mode: "pickup", location: "Cour", fee_cents: 50)
      starts_at = 2.days.from_now.change(sec: 0, usec: 0)
      point.fulfillment_slots.create!(shop: shop, starts_at: starts_at, ends_at: starts_at + 1.hour,
        closes_at: 1.day.from_now, capacity: 2)
      Cart.create!(user: buyer).tap do |basket|
        basket.cart_items.create!(product: product, quantity: 1)
        20.times do |index|
          extra = Product.create!(name: "Article #{index}", unit_code: "piece", minimum_quantity: 1, quantity_step: 1, published: true)
          extra.price_rules.create!(shop: shop, created_by: seller, price_cents: 100)
          ProductInventory.adjust!(product: extra, quantity: 2, movement_type: "receipt", reason: "Réception", actor: seller)
          basket.cart_items.create!(product: extra, quantity: 1)
        end
      end
    end
    target = ActsAsTenant.with_tenant(shop) do
      point = FulfillmentPoint.create!(name: "Autre ferme", mode: "delivery", location: "Autre cour", fee_cents: 999,
        instructions: "Entrée côté jardin")
      starts_at = 3.days.from_now.change(sec: 0, usec: 0)
      point.fulfillment_slots.create!(shop: shop, starts_at: starts_at, ends_at: starts_at + 1.hour,
        closes_at: 1.day.from_now, capacity: 1)
    end
    Current.reset
    page.driver.browser.manage.window.resize_to(375, 955)
    assert_equal 812, page.evaluate_script("window.innerHeight")

    sign_in(buyer)
    visit cart_path(cart)
    click_link "Choisir une remise"
    within(find("article", text: "Retrait · Ferme")) { click_button "Choisir ce créneau" }
    assert_text "Consultez toutes les pages d’articles avant de confirmer."
    assert_no_button "Confirmer la commande"
    click_button "Articles suivants"
    assert_text "Articles : page 2 sur 2"
    assert_no_match(/token=/i, page.current_url)
    assert_text "22,50"
    click_button "Confirmer la commande"
    assert_text "En attente de validation"
    order = ActsAsTenant.with_tenant(shop) { Order.sole }
    click_button "Se déconnecter"

    sign_in(seller)
    visit seller_order_path(order)
    [ 320, 375, 1280 ].each do |width|
      page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride",
        width: width, height: 900, deviceScaleFactor: 1, mobile: false)
      assert_equal width, page.evaluate_script("window.innerWidth")
      assert page.evaluate_script("document.documentElement.scrollWidth <= document.documentElement.clientWidth"),
        "Order page overflows at #{width}px"
      [ I18n.t("orders.workflow.propose_price_change"), I18n.t("orders.workflow.accept") ].each do |label|
        button = find_button(label, match: :first).native
        assert page.evaluate_script("arguments[0].getBoundingClientRect().right <= window.innerWidth", button),
          "#{label} extends beyond #{width}px"
      end
      assert page.evaluate_script("arguments[0].getBoundingClientRect().right <= window.innerWidth", find("#refusal_reason").native)
      next unless width == 375

      accept = find_button(I18n.t("orders.workflow.accept")).native
      page.execute_script("document.activeElement.blur(); window.scrollTo(0, 0)")
      150.times do
        page.driver.browser.action.send_keys(:tab).perform
        break if page.driver.browser.switch_to.active_element == accept
      end
      assert_equal accept, page.driver.browser.switch_to.active_element
    end
    page.driver.browser.execute_cdp("Emulation.clearDeviceMetricsOverride")
    within(find("form", text: "Pommes")) do
      fill_in "Nouveau prix unitaire en euros · Pommes", with: "3,01"
      click_button "Proposer un nouveau prix unitaire"
    end
    assert_text "Une proposition de prix attend la décision de l’acheteur."
    assert_no_button "Accepter la commande et confirmer la remise"
    click_button "Se déconnecter"

    sign_in(buyer)
    visit order_path(order)
    assert_text "23,51"
    click_button "Accepter ce nouveau prix"
    assert_text "Modification de prix acceptée"
    click_button "Se déconnecter"

    sign_in(seller)
    visit seller_order_path(order)
    click_button "Accepter la commande et confirmer la remise"
    assert_text "Acceptée"
    assert_text "Remise confirmée"
    click_button "Commencer la préparation"
    click_button "Marquer prête"
    assert_text "Prête"
    within(find("article", text: "Autre ferme")) do
      fill_in "Motif du changement de remise", with: "Accès à la cour initiale impossible"
      click_button "Proposer cette remise"
    end
    assert_text "Une proposition de remise attend la décision de l’acheteur."
    ActsAsTenant.with_tenant(shop) do
      assert_not_equal target.id, order.reload.fulfillment_slot_id
    end
    click_button "Se déconnecter"

    sign_in(buyer)
    visit order_path(order)
    assert_text "Les frais et le montant contractuels restent inchangés."
    assert_text "Entrée côté jardin"
    click_button "Accepter cette remise"
    assert_text "Changement de remise accepté"
    assert_text "En préparation"
    ActsAsTenant.with_tenant(shop) do
      assert_equal target.id, order.reload.fulfillment_slot_id
      assert_equal 50, order.fee_cents
      assert_equal 2351, order.total_cents
    end
    click_button "Se déconnecter"

    sign_in(seller)
    visit seller_order_path(order)
    assert_no_button "Confirmer la remise effectuée"
    assert_no_button "Marquer prête"
    within(find("article:has(input[name='order_event[target_slot_id]'][value='#{order.summary.fetch("slot_id")}'])")) do
      fill_in "Motif du changement de remise", with: "Proposition de retrait avant expédition"
      click_button "Proposer cette remise"
    end
    assert_text "Une proposition de remise attend la décision de l’acheteur."
    click_button "Marquer en livraison"
    assert_text "En livraison"
    assert_text "Après expédition, le passage entre retrait et livraison est bloqué"
    assert_button "Retirer la proposition de remise"
    assert_button "Confirmer la remise effectuée"
    fill_in "Message individuel concernant la remise", with: "Merci de contacter la ferme pour votre arrivée."
    click_button "Contacter cet acheteur"
    assert_text "Contact individuel concernant la remise"
    click_button "Se déconnecter"

    sign_in(buyer)
    visit order_path(order)
    assert_text "Merci de contacter la ferme pour votre arrivée."
    assert_text "Après expédition, le passage entre retrait et livraison est bloqué"
    assert_text "Proposition de retrait avant expédition"
    assert_no_button "Accepter cette remise"
    assert_button "Refuser cette remise"
    click_button "Demander l’annulation"
    assert_text "La demande d’annulation est en attente de réponse."
    click_button "Se déconnecter"

    sign_in(seller)
    visit seller_order_path(order)
    click_button "Accepter l’annulation"
    assert_text "Annulée"
    assert_equal 375, page.evaluate_script("window.innerWidth")
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
    ActsAsTenant.with_tenant(shop) do
      assert_equal 21, order.order_items.count
      assert order.order_items.all? { |item| item.stock_reservation.status == "released" }
      assert_equal 1, order.order_events.where(action: "accept_cancellation").count
    end
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

  private
    def sign_in(user)
      visit new_session_path
      fill_in "Adresse e-mail", with: user.email_address
      fill_in "Mot de passe", with: "password"
      click_button "Se connecter"
      assert_text "Se déconnecter"
      assert_text user.email_address
    end
end
