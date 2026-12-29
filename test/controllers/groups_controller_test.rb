require "test_helper"

class GroupsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @seller = users(:one)
    @buyer = users(:two)
    @seller.update!(seller: true)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Ferme test groupes")
    @invitee = User.create!(email_address: "group-invitee@example.com", password: "password",
      email_verified_at: Time.current)
    @token = nil
    ActsAsTenant.current_tenant = @shop
  end

  teardown { ActsAsTenant.current_tenant = nil }

  test "seller creates forming group and nominated buyer accepts by explicit POST only" do
    sign_in_as(@seller)
    get new_group_path
    assert_response :success

    assert_difference [ "Group.count", "GroupInvitation.count", "GroupConsent.count" ], 1 do
      post groups_path, params: {
        group: { name: "Équipe locale" },
        consent: { designated_email: @buyer.email_address, representative_name: "Représentant",
          representative_role: "Direction", confirmation_channel: "Courriel" }
      }
    end
    group = Group.order(:id).last
    assert_redirected_to group_path(group)
    assert_equal "forming", group.status
    invitation = group.group_invitations.sole
    @token = email_token_for(invitation)
    assert_not_includes invitation.token_digest, @token

    sign_in_as(@buyer)
    get show_group_invitation_path(token: @token)
    assert_response :success
    assert_equal "forming", group.reload.status
    assert_empty group.group_memberships

    post accept_group_invitation_path(token: @token)
    assert_redirected_to groups_path
    assert_equal "active", group.reload.status
    assert_equal "primary", group.group_memberships.find_by!(user: @buyer).role
  end

  test "group administrators can invite members but cannot inspect another member's orders" do
    group = create_group_for_buyer
    sign_in_as(@buyer)
    get group_path(group)
    assert_response :success
    assert_includes response.body, I18n.t("groups.member_invite")

    post group_invitations_path(group), params: {
      group_invitation: { role: "member", recipient_email: @invitee.email_address }
    }
    assert_redirected_to group_path(group)
    invitation = group.group_invitations.find_by!(recipient_email: @invitee.email_address)
    assert_nil invitation.accepted_at
    assert_not OrderPolicy.new(@buyer, Order.new(user: @invitee)).show?
  end

  test "invitation GET and POST logs filter the raw secret without consuming it on GET" do
    sign_in_as(@seller)
    post groups_path, params: {
      group: { name: "Groupe privé" },
      consent: { designated_email: @buyer.email_address, representative_name: "Représentant",
        representative_role: "Direction", confirmation_channel: "Courriel" }
    }
    group = Group.order(:id).last
    token = email_token_for(group.group_invitations.sole)
    sign_in_as(@buyer)
    output = StringIO.new
    logger = ActiveSupport::Logger.new(output, level: :debug)
    Rails.logger.broadcast_to(logger)

    get show_group_invitation_path(token:)
    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_equal "no-referrer", response.headers["Referrer-Policy"]
    assert_empty group.group_memberships
    post accept_group_invitation_path, params: { token: }
    assert_redirected_to groups_path
    assert_equal "active", group.reload.status
    assert_includes output.string, "[FILTERED]"
    assert_not_includes output.string, token
  ensure
    Rails.logger.stop_broadcasting_to(logger) if logger
  end

  test "tenant scoping prevents a buyer and another seller from opening an unrelated group" do
    group = create_group_for_buyer
    other_seller = User.create!(email_address: "other-seller@example.com", password: "password",
      email_verified_at: Time.current, seller: true)
    other_application = SellerApplication.create!(user: other_seller, status: "accepted")
    Shop.create!(user: other_seller, seller_application: other_application, name: "Autre boutique")

    sign_in_as(@invitee)
    get group_path(group)
    assert_response :not_found

    sign_in_as(other_seller)
    get group_path(group)
    assert_response :not_found
  end

  test "history details respect roles and never expose actor emails or private event data" do
    group = create_group_for_buyer
    deputy = User.create!(email_address: "history-deputy@example.com", password: "password",
      email_verified_at: Time.current)
    former = User.create!(email_address: "history-former@example.com", password: "password",
      email_verified_at: Time.current)
    suspended = User.create!(email_address: "history-suspended@example.com", password: "password",
      email_verified_at: Time.current)
    platform = User.create!(email_address: "history-platform@example.com", password: "password",
      email_verified_at: Time.current)
    platform.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Clé")
    MfaRecoveryCode.generate_for!(user: platform)
    PlatformAdminPromotion.call(user: platform)
    group.group_memberships.create!(user: deputy, role: "deputy", joined_at: Time.current)
    group.group_memberships.create!(user: @invitee, role: "member", joined_at: Time.current)
    group.group_memberships.create!(user: former, role: "member", status: "left",
      joined_at: Time.current, left_at: Time.current)
    group.group_memberships.create!(user: suspended, role: "member", status: "suspended",
      joined_at: Time.current, suspended_at: Time.current)
    group.group_events.create!(actor: @buyer, event_type: "group_updated", occurred_at: Time.current, event_data: {
      "name" => [ "Ancien nom confidentiel", "<script>Nouveau nom</script>" ],
      "fulfillment_point_id" => [ 12345, 67890 ], "place_chosen_by_administrator" => true,
      "reason" => "Motif confidentiel"
    })
    group.group_events.create!(actor: @seller, event_type: "group_updated", occurred_at: Time.current, event_data: {
      "place_chosen_by_administrator" => false
    })
    group.group_events.create!(event_type: "delivery_changed", occurred_at: Time.current, event_data: {})

    [ @buyer, deputy, @seller ].each do |actor|
      sign_in_as(actor)
      get group_path(group)
      assert_response :success
      assert_equal "private, no-store", response.headers["Cache-Control"]
      assert_select "#group-history" do
        assert_select "p", text: I18n.t("groups.history_author", author: I18n.t("groups.history_authors.administrator"))
        assert_select "p", text: I18n.t("groups.history_author", author: I18n.t("groups.history_authors.shop"))
        assert_select "p", text: I18n.t("groups.history_author", author: I18n.t("groups.history_authors.unavailable"))
        assert_select "p", text: I18n.t("groups.history_name_change",
          old: "Ancien nom confidentiel", new: "<script>Nouveau nom</script>")
        assert_select "script", count: 0
      end
      history = css_select("#group-history").first.to_html
      assert_not_includes history, @buyer.email_address
      assert_not_includes history, @seller.email_address
      assert_not_includes history, "Motif confidentiel"
      assert_not_includes history, "12345"
      assert_not_includes history, "67890"
    end

    sign_in_as(@invitee)
    get group_path(group)
    assert_response :success
    assert_select "#group-history" do
      assert_select "p", text: /Auteur/, count: 0
      assert_select "p", text: /Ancien nom confidentiel/, count: 0
    end
    assert_not_includes css_select("#group-history").first.to_html, "Motif confidentiel"

    group.group_memberships.find_by!(user: deputy).update!(role: "member")
    sign_in_as(deputy)
    get group_path(group)
    assert_response :success
    assert_select "#group-history p", text: /Auteur/, count: 0
    assert_not_includes css_select("#group-history").first.to_html, "Ancien nom confidentiel"

    [ former, suspended, platform ].each do |actor|
      sign_in_as(actor)
      Current.session.update!(mfa_verified_at: Time.current) if actor.platform_admin?
      get group_path(group)
      assert_response :not_found
    end

    sign_in_as(@buyer)
    assert_no_difference [ "GroupNotification.count", "PersonalNotification.count" ] do
      get group_path(group)
      assert_response :success
    end
  end

  test "the current group point is distinguished from a confirmed delivery without exposing its address" do
    group = create_group_for_buyer
    point = FulfillmentPoint.create!(name: "Accueil collectif", mode: "delivery",
      location: "Adresse privée du lieu", instructions: "Instructions privées")
    group.update!(fulfillment_point: point)

    sign_in_as(@buyer)
    get group_path(group)
    assert_response :success
    assert_select "#group-point", text: /Accueil collectif/
    assert_select "#group-point", text: /#{Regexp.escape(I18n.t("groups.point_notice"))}/
    assert_not_includes css_select("#group-point").first.to_html, point.location
    assert_not_includes css_select("#group-point").first.to_html, point.instructions
    point.update!(active: false)
    get group_path(group)
    assert_select "#group-point", text: /#{Regexp.escape(I18n.t("fulfillment.inactive"))}/
    group.update!(fulfillment_point: nil)
    get group_path(group)
    assert_select "#group-point", text: /#{Regexp.escape(I18n.t("groups.no_point"))}/
  end

  test "buyer can request a group and only the associated shop seller can decide it" do
    sign_in_as(@buyer)
    post group_requests_path, params: {
      group_request: { shop_id: @shop.id, group_name: "Cantine", representative_name: "Acheteur",
        representative_role: "Représentant" }
    }
    assert_redirected_to group_requests_path
    request = GroupRequest.order(:id).last
    assert_equal "pending", request.status

    sign_in_as(@buyer)
    get group_requests_path
    assert_response :success
    assert_includes response.body, "Cantine"
    assert_includes response.body, I18n.t("groups.statuses.pending")

    sign_in_as(@seller)
    post accept_seller_group_request_path(request), params: {
      consent: { designated_email: @buyer.email_address, representative_name: "Vendeur",
        representative_role: "Gérant", confirmation_channel: "Courriel" }
    }
    assert_redirected_to seller_group_requests_path

    sign_in_as(@buyer)
    get group_requests_path
    assert_response :success
    assert_includes response.body, I18n.t("groups.statuses.accepted")

    other_seller = User.create!(email_address: "another-seller@example.com", password: "password",
      email_verified_at: Time.current, seller: true)
    other_application = SellerApplication.create!(user: other_seller, status: "accepted")
    Shop.create!(user: other_seller, seller_application: other_application, name: "Deuxième boutique")
    sign_in_as(other_seller)
    get seller_group_requests_path
    assert_response :success
    assert_not_includes response.body, "Cantine"

    sign_in_as(@seller)
    get seller_group_requests_path
    assert_response :success
    assert_not_includes response.body, "Cantine"
  end

  private
    def create_group_for_buyer
      sign_in_as(@seller)
      post groups_path, params: {
        group: { name: "Groupe actif" },
        consent: { designated_email: @buyer.email_address, representative_name: "Représentant",
          representative_role: "Direction", confirmation_channel: "Courriel" }
      }
      group = Group.order(:id).last
      token = email_token_for(group.group_invitations.sole)
      sign_in_as(@buyer)
      post accept_group_invitation_path(token:)
      group.reload
    end

    def email_token_for(invitation)
      ActionMailer::Base.deliveries.filter_map do |mail|
        mail.body.decoded.match(%r{/group-invitations\?token=([A-Za-z0-9_-]+)})&.captures&.first
      end.find { |token| Digest::SHA256.hexdigest(token) == invitation.token_digest } ||
        raise("Invitation token not present in delivery")
    end
end
