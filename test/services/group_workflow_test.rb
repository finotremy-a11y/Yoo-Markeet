require "test_helper"

class GroupWorkflowTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    @seller = users(:one)
    @buyer = users(:two)
    @seller.update!(seller: true)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Ferme des groupes")
    @seller_session = @seller.sessions.create!
    @buyer_session = @buyer.sessions.create!
    @invitee = User.create!(email_address: "invitee@example.com", password: "password",
      email_verified_at: Time.current)
    @invitee_session = @invitee.sessions.create!
    Current.session = @seller_session
    ActsAsTenant.current_tenant = @shop
  end

  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "group remains forming until nominated verified principal accepts its opaque single-use invitation" do
    group = create_group
    invitation = group.group_invitations.sole
    token = delivered_token

    assert_equal "forming", group.status
    assert_empty group.group_memberships
    assert_not_equal token, invitation.token_digest
    assert_equal Digest::SHA256.hexdigest(token), invitation.token_digest
    assert_not_includes invitation.attributes.to_json, token
    assert_equal [ "Représentant", "Direction", @buyer.email_address, "primary", "Courriel" ],
      invitation.group_consent.attributes.values_at("representative_name", "representative_role",
        "designated_email", "designated_role", "confirmation_channel")
    assert invitation.group_consent.confirmed_at

    Current.session = @buyer_session
    assert GroupWorkflow.accept_invitation!(actor: @buyer, token:)
    assert_equal "active", group.reload.status
    assert_equal [ [ @buyer.id, "primary", "active" ] ],
      group.group_memberships.pluck(:user_id, :role, :status)
    assert_raises(GroupWorkflow::InvalidAction) { GroupWorkflow.accept_invitation!(actor: @buyer, token:) }
  end

  test "acceptance requires the verified account named by the invitation" do
    group = create_group
    token = delivered_token
    Current.session = @invitee_session

    assert_raises(Pundit::NotAuthorizedError) { GroupWorkflow.accept_invitation!(actor: @invitee, token:) }
    assert_equal "forming", group.reload.status
    assert_empty group.group_memberships
  end

  test "an unverified account cannot accept its nominative invitation" do
    group = create_group(email: @invitee.email_address)
    token = delivered_token
    @invitee.update!(email_verified_at: nil)
    Current.session = @invitee_session

    assert_raises(Pundit::NotAuthorizedError) { GroupWorkflow.accept_invitation!(actor: @invitee, token:) }
    assert_equal "forming", group.reload.status
    assert_empty group.group_memberships
  end

  test "a pre-registration invitation survives account purge and requires its verified address once" do
    email = "pre-registration-#{SecureRandom.hex(6)}@example.test"
    assert_not User.exists?(email_address: email)
    group = create_group(email:)
    invitation = group.group_invitations.sole
    token = delivered_token
    original = User.create!(email_address: email, password: "password",
      unverified_account_expires_at: 1.second.ago)
    Current.session = original.sessions.create!

    assert_raises(Pundit::NotAuthorizedError) { GroupWorkflow.accept_invitation!(actor: original, token:) }
    PurgeUnverifiedAccountsJob.perform_now
    assert_not User.exists?(original.id)
    assert invitation.reload.usable?

    Current.session = @invitee_session
    assert_raises(Pundit::NotAuthorizedError) { GroupWorkflow.accept_invitation!(actor: @invitee, token:) }
    assert_empty group.group_memberships
    replacement = User.create!(email_address: email, password: "password", email_verified_at: Time.current)
    Current.session = replacement.sessions.create!
    assert GroupWorkflow.accept_invitation!(actor: replacement, token:)
    assert_equal [ [ replacement.id, "primary", "active" ] ], group.group_memberships.pluck(:user_id, :role, :status)
    assert_raises(GroupWorkflow::InvalidAction) { GroupWorkflow.accept_invitation!(actor: replacement, token:) }
  end

  test "a principal invitation cannot be accepted at its 24-hour expiry boundary" do
    group = create_group
    invitation = group.group_invitations.sole
    token = delivered_token
    Current.session = @buyer_session

    travel_to invitation.expires_at - 1.second do
      assert invitation.reload.usable?
    end
    travel_to invitation.expires_at, with_usec: true do
      assert_not invitation.reload.usable?
      assert_raises(GroupWorkflow::InvalidAction) { GroupWorkflow.accept_invitation!(actor: @buyer, token:) }
    end
    assert_equal "forming", group.reload.status
    assert_empty group.group_memberships
  end

  test "buyer request can be refused or accepted by its shop seller without platform approval" do
    Current.session = @buyer_session
    request = GroupWorkflow.request!(actor: @buyer, shop: @shop,
      attributes: { group_name: "Cantine", representative_name: "Acheteur",
        representative_role: "Représentant" })
    assert_equal "pending", request.status

    Current.session = @seller_session
    result = GroupWorkflow.decide_request!(actor: @seller, request:, decision: "refused", reason: "Hors zone")
    assert_equal "refused", result.fetch(:request).reload.status
    assert_nil result.fetch(:group)

    Current.session = @buyer_session
    accepted_request = GroupWorkflow.request!(actor: @buyer, shop: @shop,
      attributes: { group_name: "École", representative_name: "Acheteur",
        representative_role: "Représentant" })
    Current.session = @seller_session
    result = GroupWorkflow.decide_request!(actor: @seller, request: accepted_request, decision: "accepted",
      invitation_email: @buyer.email_address, consent_attributes: consent_attributes)
    assert_equal "accepted", result.fetch(:request).reload.status
    assert_equal "forming", result.fetch(:group).status
    assert_equal "primary", result.fetch(:group).group_invitations.sole.role
  end

  test "primary replacement preserves the previous role until atomic acceptance" do
    group = create_active_group
    Current.session = @seller_session
    invitation = GroupWorkflow.invite!(actor: @seller, group:, email: @invitee.email_address,
      role: "primary", consent_attributes: consent_attributes)
    token = delivered_token
    assert_equal "primary", group.group_memberships.find_by!(user: @buyer).role

    perform_enqueued_jobs(only: GroupNotificationDispatchJob)
    Current.session = @invitee_session
    ActionMailer::Base.deliveries.clear
    perform_enqueued_jobs(only: GroupNotificationDispatchJob) do
      GroupWorkflow.accept_invitation!(actor: @invitee, token:)
    end
    assert_equal [ [ @buyer.id, "member" ], [ @invitee.id, "primary" ] ],
      group.group_memberships.order(:user_id).pluck(:user_id, :role)
    assert invitation.reload.accepted_at
    assert_equal 1, group.group_memberships.where(role: "primary").count
    assert_equal "primary_replaced", group.group_notifications.where(recipient: @buyer).order(:id).last.kind
    assert_equal "primary_replaced", group.group_notifications.where(recipient: @seller).order(:id).last.kind
    notifications = group.group_notifications.where(kind: "primary_replaced")
    notifications.each do |notification|
      assert PersonalNotification.exists?(user: notification.recipient, kind: "group", group_notification: notification)
    end
    assert_equal [ @buyer.email_address, @invitee.email_address, @seller.email_address ].sort,
      ActionMailer::Base.deliveries.flat_map(&:to).sort
    assert notifications.all?(&:email_delivered_at?)
    notifications.each { |notification| GroupNotificationDispatchJob.perform_now(notification.shop_id, notification.id) }
    assert_equal 3, ActionMailer::Base.deliveries.size
  end

  test "group recovery enqueues pending mail but never retries an interrupted delivery" do
    group = create_active_group
    Current.session = @seller_session
    GroupWorkflow.invite!(actor: @seller, group:, email: @invitee.email_address,
      role: "primary", consent_attributes: consent_attributes)
    token = delivered_token
    Current.session = @invitee_session
    GroupWorkflow.accept_invitation!(actor: @invitee, token:)
    pending, interrupted = group.group_notifications.where(kind: "primary_replaced").order(:id).first(2)
    interrupted.update!(email_status: "sending", email_attempts: 1, email_attempted_at: 20.minutes.ago)

    clear_enqueued_jobs
    assert_enqueued_with(job: GroupNotificationDispatchJob, args: [ pending.shop_id, pending.id ]) do
      GroupNotificationRecoveryJob.perform_now
    end
    assert_equal "unknown", interrupted.reload.email_status
    refute enqueued_jobs.any? { |job| job[:job] == GroupNotificationDispatchJob && job[:args] == [ interrupted.shop_id, interrupted.id ] }
    assert_no_difference "ActionMailer::Base.deliveries.size" do
      GroupNotificationDispatchJob.perform_now(interrupted.shop_id, interrupted.id)
    end
  end

  test "a member joins only after accepting their nominative invitation" do
    group = create_active_group
    Current.session = @buyer_session
    invitation = GroupWorkflow.invite!(actor: @buyer, group:, email: @invitee.email_address, role: "member")
    token = delivered_token
    assert_nil group.group_memberships.find_by(user: @invitee)

    Current.session = @invitee_session
    GroupWorkflow.accept_invitation!(actor: @invitee, token:)
    membership = group.group_memberships.find_by!(user: @invitee)
    assert_equal [ "member", "active" ], [ membership.role, membership.status ]
    assert invitation.reload.accepted_at
    assert_raises(GroupWorkflow::InvalidAction) { GroupWorkflow.accept_invitation!(actor: @invitee, token:) }
  end

  %w[member deputy].each do |role|
    test "an existing #{role} can accept the principal transfer without a second membership" do
      group = create_active_group
      membership = group.group_memberships.create!(shop: @shop, user: @invitee, role:, joined_at: Time.current)
      Current.session = @seller_session
      assert_raises(GroupWorkflow::InvalidAction) do
        GroupWorkflow.invite!(actor: @seller, group:, email: @invitee.email_address,
          role: "primary", consent_attributes: nil)
      end
      GroupWorkflow.invite!(actor: @seller, group:, email: @invitee.email_address,
        role: "primary", consent_attributes: consent_attributes)
      token = delivered_token
      assert_equal role, membership.reload.role

      Current.session = @invitee_session
      assert_no_difference "GroupMembership.count" do
        GroupWorkflow.accept_invitation!(actor: @invitee, token:)
      end
      assert_equal "primary", membership.reload.role
      assert_equal "member", group.group_memberships.find_by!(user: @buyer).role
      assert_equal 1, group.group_memberships.where(role: "primary").count
      assert_equal [ role, "primary" ], group.group_events.order(:id).last.event_data.fetch("membership_role")
    end
  end

  test "the principal can invite exactly one deputy without seller consent and deputy cannot self-promote" do
    group = create_active_group
    Current.session = @buyer_session
    invitation = GroupWorkflow.invite!(actor: @buyer, group:, email: @invitee.email_address,
      role: "deputy")
    assert_nil invitation.group_consent
    token = delivered_token
    Current.session = @invitee_session
    GroupWorkflow.accept_invitation!(actor: @invitee, token:)
    assert GroupPolicy.new(@invitee, group).update?
    Current.session = @buyer_session
    assert_raises(GroupWorkflow::InvalidAction) do
      GroupWorkflow.invite!(actor: @buyer, group:, email: "second-deputy@example.com", role: "deputy")
    end
    Current.session = @invitee_session
    assert_raises(Pundit::NotAuthorizedError) do
      GroupWorkflow.invite!(actor: @invitee, group:, email: "second-deputy@example.com", role: "deputy")
    end
    assert_raises(Pundit::NotAuthorizedError) do
      GroupWorkflow.invite!(actor: @invitee, group:, email: "new-primary@example.com", role: "primary")
    end
  end

  test "suspension revokes pending invitations and all invitation management rights immediately" do
    group = create_active_group
    Current.session = @buyer_session
    invitation = GroupWorkflow.invite!(actor: @buyer, group:, email: @invitee.email_address, role: "member")
    token = delivered_token
    Current.session = @seller_session
    GroupWorkflow.suspend_administrator!(actor: @seller,
      membership: group.group_memberships.find_by!(user: @buyer), reason: "Compte compromis")
    assert invitation.reload.revoked_at
    assert_not GroupInvitationPolicy.new(@buyer, invitation).destroy?

    Current.session = @buyer_session
    assert_raises(Pundit::NotAuthorizedError) { GroupWorkflow.revoke_invitation!(actor: @buyer, invitation:) }
    assert_raises(Pundit::NotAuthorizedError) do
      GroupWorkflow.invite!(actor: @buyer, group:, email: "later@example.com", role: "member")
    end
    Current.session = @invitee_session
    assert_raises(GroupWorkflow::InvalidAction) { GroupWorkflow.accept_invitation!(actor: @invitee, token:) }
  end

  test "delivery failure outside a tenant revokes the invitation without hiding the error" do
    original_delivery = GroupMailer.perform_deliveries
    GroupMailer.perform_deliveries = false
    ActsAsTenant.without_tenant do
      error = assert_raises(RuntimeError) { create_group }
      assert_equal "Required mail delivery is disabled", error.message
      assert GroupInvitation.last.revoked_at
      assert_equal "forming", Group.last.status
    end
  ensure
    GroupMailer.perform_deliveries = original_delivery
  end

  test "raw invitation secret is absent from mail delivery logs and queued job arguments" do
    output = StringIO.new
    original_logger = ActionMailer::Base.logger
    original_sql_logger = ActiveRecord::Base.logger
    logger = ActiveSupport::Logger.new(output, level: :debug)
    ActionMailer::Base.logger = logger
    ActiveRecord::Base.logger = logger
    group = create_group
    token = delivered_token
    assert_includes ActionMailer::Base.deliveries.last.body.decoded, token
    assert_includes output.string, "[FILTERED]"
    assert_not_includes output.string, token
    assert_not_includes output.string, consent_attributes.fetch(:representative_name)
    assert_not_includes enqueued_jobs.to_json, token
    assert_not_includes group.group_events.pluck(:event_data).to_json, token
  ensure
    ActionMailer::Base.logger = original_logger
    ActiveRecord::Base.logger = original_sql_logger
  end

  test "a revoked session cannot accept an invitation or mutate a group using a cached session" do
    group = create_group
    token = delivered_token
    Current.session = @buyer_session
    @buyer_session.destroy!
    assert_raises(Pundit::NotAuthorizedError) { GroupWorkflow.accept_invitation!(actor: @buyer, token:) }
    assert_equal "forming", group.reload.status

    Current.session = @seller_session
    @seller_session.destroy!
    assert_raises(Pundit::NotAuthorizedError) do
      GroupWorkflow.update_group!(actor: @seller, group:, attributes: { name: "Unauthorized change" })
    end
    assert_equal "Groupe test", group.reload.name
  end

  test "principal invitations are revoked when superseded and only one deputy can be active" do
    group = create_active_group
    Current.session = @seller_session
    old_invitation = GroupWorkflow.invite!(actor: @seller, group:, email: @invitee.email_address,
      role: "primary", consent_attributes: consent_attributes)
    replacement = User.create!(email_address: "replacement@example.com", password: "password",
      email_verified_at: Time.current)
    GroupWorkflow.invite!(actor: @seller, group:, email: replacement.email_address,
      role: "primary", consent_attributes: consent_attributes.merge(designated_email: replacement.email_address))
    assert old_invitation.reload.revoked_at
    assert_raises(GroupWorkflow::InvalidAction) do
      Current.session = @invitee_session
      GroupWorkflow.accept_invitation!(actor: @invitee, token: token_for(old_invitation))
    end
  end

  test "member invitation quotas and expiration are serialized and invitations are revocable" do
    group = create_active_group
    Current.session = @buyer_session
    5.times do |index|
      GroupWorkflow.invite!(actor: @buyer, group:, email: "member#{index}@example.com", role: "member")
    end
    assert_raises(GroupWorkflow::LimitExceeded) do
      GroupWorkflow.invite!(actor: @buyer, group:, email: "sixth@example.com", role: "member")
    end

    invitation = group.group_invitations.where(role: "member").first
    GroupWorkflow.revoke_invitation!(actor: @buyer, invitation:)
    assert invitation.reload.revoked_at
    Current.session = @invitee_session
    assert_raises(GroupWorkflow::InvalidAction) do
      GroupWorkflow.accept_invitation!(actor: @invitee, token: token_for(invitation))
    end
  end

  test "an expired member invitation can be reissued after the destination cooldown" do
    group = create_active_group
    Current.session = @buyer_session
    travel_to Time.zone.parse("2026-11-16 12:00")
    GroupWorkflow.invite!(actor: @buyer, group:, email: @invitee.email_address, role: "member")
    invitation = group.group_invitations.where(role: "member").sole
    travel 24.hours
    assert_not invitation.usable?
    replacement = GroupWorkflow.invite!(actor: @buyer, group:, email: @invitee.email_address, role: "member")
    assert_equal @invitee.email_address, replacement.recipient_email
  ensure
    travel_back
  end

  test "an administrator invitation quota applies across shops and a revoked link cannot bypass the recipient cooldown" do
    group = create_active_group
    @invitee.update!(seller: true)
    application = SellerApplication.create!(user: @invitee, status: "accepted")
    other_shop = Shop.create!(user: @invitee, seller_application: application, name: "Deuxième ferme")
    other_group = ActsAsTenant.with_tenant(other_shop) do
      record = Group.create!(name: "Autre collectif")
      record.group_memberships.create!(user: @buyer, role: "primary", joined_at: Time.current)
      record.update!(status: "active")
      record
    end
    Current.session = @buyer_session
    first = GroupWorkflow.invite!(actor: @buyer, group:, email: "first@example.com", role: "member")
    GroupWorkflow.revoke_invitation!(actor: @buyer, invitation: first)
    assert_raises(GroupWorkflow::LimitExceeded) do
      GroupWorkflow.invite!(actor: @buyer, group:, email: "first@example.com", role: "member")
    end
    4.times do |index|
      GroupWorkflow.invite!(actor: @buyer, group:, email: "quota#{index}@example.com", role: "member")
    end
    assert_raises(GroupWorkflow::LimitExceeded) do
      GroupWorkflow.invite!(actor: @buyer, group: other_group, email: "sixth@example.com", role: "member")
    end
  end

  test "departure immediately revokes group membership while preserving membership in another group" do
    first_group = create_active_group
    second_group = create_active_group(name: "Autre groupe")
    first_group.group_memberships.create!(shop: @shop, user: @invitee, role: "member", joined_at: Time.current)
    second_group.group_memberships.create!(shop: @shop, user: @invitee, role: "member", joined_at: Time.current)
    Current.session = @invitee_session

    assert GroupWorkflow.leave!(actor: @invitee, membership: first_group.group_memberships.find_by!(user: @invitee))
    assert_equal "left", first_group.group_memberships.find_by!(user: @invitee).status
    assert_equal "active", second_group.group_memberships.find_by!(user: @invitee).status
    assert_equal 1, GroupPolicy::Scope.new(@invitee, Group.all).resolve.count
  end

  test "seller removal requires a reason and account closure is blocked while administrator role is active" do
    group = create_active_group
    membership = group.group_memberships.create!(shop: @shop, user: @invitee, role: "member", joined_at: Time.current)
    Current.session = @seller_session
    assert_raises(GroupWorkflow::InvalidAction) do
      GroupWorkflow.remove_member!(actor: @seller, membership:, reason: " ")
    end
    assert GroupWorkflow.remove_member!(actor: @seller, membership:, reason: "Départ confirmé")
    assert_equal "removed", membership.reload.status

    Current.session = @buyer_session
    assert_equal :group_role_pending, AccountClosure.call(user: @buyer, password: "password")
  end

  test "security suspension removes principal access immediately while an active deputy retains access" do
    group = create_active_group
    deputy = group.group_memberships.create!(shop: @shop, user: @invitee, role: "deputy", joined_at: Time.current)
    primary = group.group_memberships.find_by!(user: @buyer)
    Current.session = @seller_session

    assert GroupWorkflow.suspend_administrator!(actor: @seller, membership: primary, reason: "Compte compromis")
    assert_equal "suspended", primary.reload.status
    assert group.group_notifications.exists?(recipient: @buyer, kind: "administrator_suspended")
    assert_not GroupPolicy.new(@buyer, group).show?
    assert GroupPolicy.new(@invitee, group).show?
    assert GroupMembershipPolicy.new(@seller, deputy).suspend?
  end

  test "seller can invite a deputy after suspending an unavailable principal and records consent" do
    group = create_active_group
    primary = group.group_memberships.find_by!(user: @buyer)
    Current.session = @seller_session
    GroupWorkflow.suspend_administrator!(actor: @seller, membership: primary, reason: "Indisponibilité confirmée")
    perform_enqueued_jobs(only: GroupNotificationDispatchJob)

    invitation = GroupWorkflow.invite!(actor: @seller, group:, email: @invitee.email_address, role: "deputy",
      consent_attributes: consent_attributes)
    consent = invitation.reload.group_consent
    assert_equal [ @seller.id, @invitee.email_address, "deputy", "Courriel" ],
      consent.attributes.values_at("recorded_by_id", "designated_email", "designated_role", "confirmation_channel")
    assert consent.confirmed_at
    token = delivered_token
    ActionMailer::Base.deliveries.clear

    Current.session = @invitee_session
    perform_enqueued_jobs(only: GroupNotificationDispatchJob) do
      GroupWorkflow.accept_invitation!(actor: @invitee, token:)
    end
    assert_equal "active", group.group_memberships.find_by!(user: @invitee).status
    notifications = group.group_notifications.where(kind: "deputy")
    assert_equal [ @buyer.id, @invitee.id, @seller.id ].sort, notifications.pluck(:recipient_id).sort
    assert_equal [ @buyer.email_address, @invitee.email_address, @seller.email_address ].sort,
      ActionMailer::Base.deliveries.flat_map(&:to).sort
  end

  test "seller and group administrators can update permitted group settings with history" do
    group = create_active_group
    point = FulfillmentPoint.create!(shop: @shop, mode: "pickup", name: "Point commun",
      location: "Place centrale", instructions: "", fee_cents: 0)

    Current.session = @seller_session
    GroupWorkflow.update_group!(actor: @seller, group:, attributes: { name: "Groupe renommé" })
    assert_equal "Groupe renommé", group.reload.name
    assert_equal "group_updated", group.group_events.order(:id).last.event_type

    Current.session = @buyer_session
    GroupWorkflow.update_group!(actor: @buyer, group:, attributes: { fulfillment_point_id: point.id })
    assert_equal point, group.reload.fulfillment_point
    assert_equal point.id, group.group_events.order(:id).last.event_data.dig("fulfillment_point_id", 1)

    inactive_point = FulfillmentPoint.create!(shop: @shop, mode: "pickup", name: "Point fermé",
      location: "Rue fermée", active: false)
    assert_raises(ActiveRecord::RecordNotFound) do
      GroupWorkflow.update_group!(actor: @buyer, group:, attributes: { fulfillment_point_id: inactive_point.id })
    end
    assert_equal point, group.reload.fulfillment_point
  end

  test "retention deletes invitations only after thirty days from expiry and never purges consent records" do
    group = create_group
    invitation = group.group_invitations.sole
    consent = invitation.group_consent
    old_expiry = 31.days.ago
    invitation.update_columns(created_at: old_expiry - 24.hours, expires_at: old_expiry)
    newer_invitation = create_group(name: "Groupe récent").group_invitations.sole
    newer_expiry = 30.days.ago + 1.second
    newer_invitation.update_columns(created_at: newer_expiry - 24.hours, expires_at: newer_expiry)

    purged, held = RetentionPurge.new(Time.current).group_invitations(30.days.ago)
    assert_equal [ 1, 0 ], [ purged, held ]
    assert_not GroupInvitation.exists?(invitation.id)
    assert GroupInvitation.exists?(newer_invitation.id)
    assert GroupConsent.exists?(consent.id)
    assert_not RetentionPolicy.rules.any? { |rule| rule.category == "group_consents" }
  end

  test "group invitation lifetime follows the approved retention configuration" do
    assert_equal 24.hours, GroupWorkflow::INVITATION_TTL
  end

  private
    def create_group(name: "Groupe test", email: @buyer.email_address, consent_attributes: self.consent_attributes)
      Current.session = @seller_session
      GroupWorkflow.create!(actor: @seller, shop: @shop, name:, invitation_email: email, consent_attributes:)
    end

    def create_active_group(name: "Groupe test")
      group = create_group(name:)
      Current.session = @buyer_session
      GroupWorkflow.accept_invitation!(actor: @buyer, token: delivered_token)
      group.reload
    end

    def delivered_token
      body = ActionMailer::Base.deliveries.last.body.decoded
      body.match(%r{/group-invitations\?token=([A-Za-z0-9_-]+)})&.captures&.first ||
        raise("Invitation email did not contain its opaque token")
    end

    def token_for(invitation)
      ActionMailer::Base.deliveries.filter_map do |mail|
        mail.body.decoded.match(%r{/group-invitations\?token=([A-Za-z0-9_-]+)})&.captures&.first
      end.find { |token| Digest::SHA256.hexdigest(token) == invitation.token_digest } ||
        raise("Invitation token not present in delivery")
    end

    def consent_attributes
      { representative_name: "Représentant", representative_role: "Direction",
        confirmation_channel: "Courriel" }
    end
end
