require "application_system_test_case"

class GroupsSystemTest < ApplicationSystemTestCase
  setup do
    @seller = users(:one)
    @buyer = users(:two)
    @seller.update!(seller: true)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Ferme des groupes")
    @member = User.create!(email_address: "group-mobile@example.com", password: "password",
      email_verified_at: Time.current)
    page.driver.browser.manage.window.resize_to(375, 955)
    assert_equal 812, page.evaluate_script("window.innerHeight")
  end

  teardown do
    Current.reset
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

  test "seller nominates a principal who invites a member and departure immediately removes access on mobile" do
    sign_in(@seller)
    click_link "Mes groupes"
    click_link "Créer un groupe"
    fill_in "Nom du groupe", with: "Collectif local"
    fill_in "Adresse e-mail de la personne invitée", with: @buyer.email_address
    fill_in "Votre nom", with: "Représentant"
    fill_in "Votre rôle dans l’entreprise ou le collectif", with: "Direction"
    fill_in "Canal de la confirmation écrite", with: "Courriel"
    click_button "Créer le groupe et inviter le responsable principal"
    assert_text "En constitution"
    group = ActsAsTenant.with_tenant(@shop) { Group.sole }
    principal_url = invitation_url
    click_button "Se déconnecter"

    sign_in(@buyer)
    visit principal_url
    assert_text "Administrateur principal"
    click_button "Accepter l’invitation"
    assert_text "votre appartenance au groupe est active"
    click_link "Collectif local"
    ids = all("[id]", visible: :all).map { |element| element[:id] }
    assert_equal ids.uniq, ids
    within('form:has(input[value="member"])') do
      fill_in "Adresse e-mail de la personne invitée", with: @member.email_address
      click_button "Envoyer l’invitation"
    end
    assert_text "Invitation envoyée."
    member_url = invitation_url
    click_button "Se déconnecter"

    sign_in(@member)
    visit member_url
    click_button "Accepter l’invitation"
    click_link "Collectif local"
    assert_no_button "Enregistrer"
    assert_no_button "Envoyer l’invitation"
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
    click_button "Quitter ce groupe"
    assert_text "Vous avez quitté le groupe."
    assert_no_link "Collectif local"
    assert_not ActsAsTenant.with_tenant(@shop) {
      GroupPolicy.new(@member, group).show?
    }
  end

  test "administrator can reach the current point and history by keyboard on mobile and desktop" do
    group = ActsAsTenant.with_tenant(@shop) do
      point = FulfillmentPoint.create!(name: "Accueil collectif", mode: "delivery", location: "Adresse privée")
      group = Group.create!(name: "Collectif local", fulfillment_point: point)
      group.group_memberships.create!(user: @buyer, role: "primary", joined_at: Time.current)
      group.update!(status: "active")
      group.group_events.create!(actor: @buyer, event_type: "group_updated", occurred_at: Time.current,
        event_data: { "name" => [ "Ancien collectif", "Collectif local" ], "place_chosen_by_administrator" => true })
      group
    end
    sign_in(@buyer)
    visit group_dashboard_path(group)
    [ 320, 375, 1280 ].each do |width|
      page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride",
        width:, height: 900, deviceScaleFactor: 1, mobile: false)
      assert_equal width, page.evaluate_script("window.innerWidth")
      assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
    end
    page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride",
      width: 320, height: 900, deviceScaleFactor: 1, mobile: false)
    link = find_link(I18n.t("group_deliveries.manage_point"))
    page.execute_script("arguments[0].focus()", link)
    assert_equal I18n.t("group_deliveries.manage_point"), page.driver.browser.switch_to.active_element.text
    page.driver.browser.switch_to.active_element.send_keys(:enter)
    assert_selector "#group-point", text: "Accueil collectif"
    assert_selector "#group-history", text: "Ancien collectif"
    assert_no_text "Adresse privée"
    [ 320, 375, 1280 ].each do |width|
      page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride",
        width:, height: 900, deviceScaleFactor: 1, mobile: false)
      assert_equal width, page.evaluate_script("window.innerWidth")
      assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
    end
  ensure
    page.driver.browser.execute_cdp("Emulation.clearDeviceMetricsOverride")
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

    def invitation_url
      ActionMailer::Base.deliveries.last.body.decoded.match(%r{https?://\S+/group-invitations\?token=[A-Za-z0-9_-]+})[0]
        .sub(%r{https?://[^/]+}, SYSTEM_TEST_ORIGIN)
    end
end
