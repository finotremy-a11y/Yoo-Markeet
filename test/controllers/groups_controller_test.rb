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
