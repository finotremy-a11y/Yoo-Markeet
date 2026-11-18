require "test_helper"
require_relative "../support/group_order_test_setup"

class CommunicationModerationTest < ActiveSupport::TestCase
  include GroupOrderTestSetup

  setup do
    build_group_order_scenario
    @admin = User.create!(email_address: "moderator-#{SecureRandom.hex(6)}@example.com", password: "password",
      email_verified_at: Time.current)
    @admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Key")
    MfaRecoveryCode.generate_for!(user: @admin)
    PlatformAdminPromotion.call(user: @admin)
    @admin_session = @admin.sessions.create!(mfa_verified_at: Time.current)
  end

  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "only an actual participant reports a readable message and reports do not hide automatically" do
    message = direct_message
    Current.session = @member_session
    report = CommunicationModeration.report!(actor: @member, message:, reason: "Private report")
    assert_equal report.id, CommunicationModeration.report!(actor: @member, message:, reason: "Retry").id
    assert_equal "published", message.reload.status
    assert_equal "open", report.status
    assert_nil report.shop_id
    Current.session = @outsider_session
    assert_raises(Pundit::NotAuthorizedError) { CommunicationModeration.report!(actor: @outsider, message:, reason: "Foreign") }
    Current.session = @admin_session
    assert_raises(Pundit::NotAuthorizedError) { CommunicationModeration.report!(actor: @admin, message:, reason: "Not a participant") }
  end

  test "moderator outside participation needs live MFA and reason and hides evidence rather than deleting it" do
    message = direct_message
    Current.session = @admin_session
    assert ConversationPolicy.new(@admin, message.conversation).show?
    assert_raises(Pundit::NotAuthorizedError) { ConversationAccess.authorize!(actor: @admin, conversation: message.conversation) }
    assert_difference "PlatformAdminAccessLog.count", 1 do
      ConversationAccess.authorize!(actor: @admin, conversation: message.conversation, reason: "Investigate")
    end
    event = moderate(message, "hide_message")
    assert_equal "hidden", message.reload.status
    assert_equal "Private body", message.body
    assert_not MessagePolicy.new(@member, message).show?
    assert MessagePolicy.new(@admin, message).show?
    assert event.reviewable_by?(@buyer)
    assert_not event.reviewable_by?(@member)
    assert PersonalNotification.exists?(user: @buyer, moderation_event_id: event.id)
    @admin_session.update!(mfa_verified_at: nil)
    assert_raises(Pundit::NotAuthorizedError) { moderate(@member, "suspend_account") }
  end

  test "account suspension revokes sessions blocks deferred sends and preserves personal order price fee stock and payment data" do
    order = submit_group_order(@member)
    original = order.attributes
    stock = @product.inventory.attributes
    Current.session = @member_session
    conversation = ConversationWorkflow.create!(actor: @member, scope_kind: "direct", subject: "Pending", recipient: @buyer)
    draft = conversation.messages.create!(author: @member, body: "Unsent", idempotency_key: "pending", status: "pending_scan")
    event = moderate(@member, "suspend_account")
    assert_not @member.reload.active?
    assert_not @member.may_perform?(:order)
    assert_not Session.exists?(@member_session.id)
    assert_equal "hidden", draft.reload.status
    assert_equal original, order.reload.attributes
    assert_equal stock, @product.inventory.reload.attributes
    assert OrderPolicy.new(@member, order).show?
    assert_equal [ order.id ], OrderPolicy::Scope.new(@member, Order.all).resolve.pluck(:id)
    assert event.reviewable_by?(@member)
    assert_not MessagePolicy.new(@member, draft).show?
    moderate(@member, "reactivate_account")
    assert @member.reload.active?
    assert_equal "hidden", draft.reload.status
    assert_nil draft.published_at
    assert ConversationPolicy.new(@member, conversation).show?
    assert_not MessagePolicy.new(@member, draft).show?
    assert_not MessagePolicy::Scope.new(@member, Message.where(id: draft.id)).resolve.exists?
    assert_equal original, order.reload.attributes
  end

  test "restricted support session permits only the subject review not old conversations or third party data" do
    message = direct_message
    event = moderate(@buyer, "suspend_account")
    Current.session = @buyer.sessions.create!(restricted: true)
    review = CommunicationModeration.review!(actor: @buyer, event:)
    assert_equal review.id, CommunicationModeration.review!(actor: @buyer, event:).id
    assert @buyer.moderation_review_conversation?(review.conversation)
    assert ConversationPolicy.new(@buyer, review.conversation).update?
    assert_not ConversationPolicy.new(@buyer, message.conversation).show?
    assert_not ConversationPolicy.new(@member, review.conversation).show?
    assert_equal [ review.conversation_id ], ConversationPolicy::Scope.new(@buyer, Conversation.all).resolve.pluck(:id)
    posted = MessageWorkflow.publish!(actor: @buyer, conversation: review.conversation, body: "Please review",
      idempotency_key: "review")
    assert_equal "published", posted.status
    assert_raises(Pundit::NotAuthorizedError) do
      ConversationWorkflow.create!(actor: @buyer, scope_kind: "direct", subject: "Bypass", recipient: @outsider)
    end
    Current.session = @member_session
    assert_raises(Pundit::NotAuthorizedError) { CommunicationModeration.review!(actor: @member, event:) }
  end

  test "group suspension is read only and reactivation preserves revoked invitations and requires accepted active principal" do
    Current.session = @buyer_session
    conversation = ConversationWorkflow.create!(actor: @buyer, scope_kind: "group", shop: @shop, group: @group, subject: "Group")
    message = MessageWorkflow.publish!(actor: @buyer, conversation:, body: "History", idempotency_key: "history")
    GroupWorkflow.invite!(actor: @buyer, group: @group, email: @outsider.email_address, role: "member")
    invitation = @group.group_invitations.order(:id).last
    GroupWorkflow.revoke_invitation!(actor: @buyer, invitation:)
    event = moderate(@group, "suspend_group")
    assert_equal "suspended", @group.reload.status
    assert_equal "active", @group.moderation_previous_status
    assert MessagePolicy.new(@member, message).show?
    assert_not ConversationPolicy.new(@member, conversation.reload).update?
    assert_not ConversationPolicy.new(@outsider, conversation).show?
    Current.session = @buyer_session
    assert_raises(GroupWorkflow::InvalidAction) do
      GroupWorkflow.invite!(actor: @buyer, group: @group, email: @outsider.email_address, role: "member")
    end
    @group.group_memberships.find_by!(user: @buyer).update!(status: "suspended", suspended_at: Time.current)
    assert_raises(CommunicationModeration::InvalidAction) { moderate(@group, "reactivate_group") }
    @group.group_memberships.find_by!(user: @buyer).update!(status: "active", suspended_at: nil)
    moderate(@group, "reactivate_group")
    assert_equal "active", @group.reload.status
    assert invitation.reload.revoked_at
    assert event.reload.closed_at
  end

  test "review closure releases only its own holds and granting account review revokes restricted sessions" do
    event = moderate(@member, "suspend_account")
    restricted = @member.sessions.create!(restricted: true)
    Current.session = restricted
    review = CommunicationModeration.review!(actor: @member, event:)
    Current.session = @admin_session
    independent = RetentionHold.place!(record: event, reason: "Independent dispute", actor: @admin)
    CommunicationModeration.close_review!(actor: @admin, review:, outcome: "grant_review", reason: "Lift restriction", access_reason: "Review")
    assert @member.reload.active?
    assert_not Session.exists?(restricted.id)
    assert review.reload.closed_at
    assert RetentionHold.find(independent.id).released_at.nil?
    assert_not RetentionHold.active.exists?(reason: "moderation_review:#{review.id}")
    assert_equal "closed", review.conversation.reload.status
  end

  test "suspending a lower id seller prelocks seller and administrator in delivery order before the MFA session" do
    assert_operator @seller.id, :<, @admin.id
    locks = capture_row_locks { moderate(@seller, "suspend_account") }
    assert_sorted_account_locks(locks, @seller)
    assert @seller.reload.moderation_suspended?
  end

  test "closing account review prelocks seller and administrator in delivery order before the MFA session" do
    event = moderate(@seller, "suspend_account")
    Current.session = @seller.sessions.create!(restricted: true)
    review = CommunicationModeration.review!(actor: @seller, event:)
    Current.session = @admin_session
    locks = capture_row_locks do
      CommunicationModeration.close_review!(actor: @admin, review:, outcome: "grant_review",
        reason: "Lift restriction", access_reason: "Review")
    end
    assert_sorted_account_locks(locks, @seller)
    assert @seller.reload.active?
    assert review.reload.closed_at
  end

  test "unverified account cleanup preserves a suspended account and its retained decision" do
    unverified = User.create!(email_address: "moderation-unverified@example.com", password: "password",
      unverified_account_expires_at: 1.day.ago)
    event = moderate(unverified, "suspend_account")
    PurgeUnverifiedAccountsJob.perform_now
    assert User.exists?(unverified.id)
    moderate(unverified, "reactivate_account")
    PurgeUnverifiedAccountsJob.perform_now
    assert User.exists?(unverified.id)
    assert_equal unverified.id, event.reload.subject_user_id
  end

  test "report and decision retention map existing 12 and 36 month categories and holds prevent evidence purge" do
    message = direct_message
    Current.session = @member_session
    report = CommunicationModeration.report!(actor: @member, message:, reason: "Private report")
    moderate(report, "dismiss_report")
    event = CommunicationModerationEvent.find_by!(message_report_id: report.id)
    Current.session = @admin_session
    hold = RetentionHold.place!(record: report, reason: "Dispute", actor: @admin)
    travel 13.months do
      assert_equal [ 0, 1 ], CommunicationModerationRetention.reports(12.months.ago)
      Current.session = @admin.sessions.create!(mfa_verified_at: Time.current)
      hold.release!(actor: @admin)
      assert_equal [ 1, 0 ], CommunicationModerationRetention.reports(12.months.ago)
      assert_not MessageReport.exists?(report.id)
      assert_equal @member.id, event.reload.subject_user_id
      assert_nil event.message_report_id
      assert_equal [ 0, 0 ], CommunicationModerationRetention.decisions(36.months.ago)
    end
    travel 37.months do
      assert_equal [ 1, 0 ], CommunicationModerationRetention.decisions(36.months.ago)
      assert event.reload.anonymized_at
      assert_nil event.subject_user_id
      assert_equal RetentionHold::REDACTED_REASON, event.reason
      assert_not PersonalNotification.exists?(moderation_event_id: event.id)
    end
  end

  private
    def capture_row_locks
      locks = []
      subscriber = lambda do |event|
        payload = event.payload
        next unless payload[:sql].match?(/\bFOR (?:NO KEY )?UPDATE\b/)

        locks << { sql: payload[:sql], binds: payload[:binds].map(&:value_for_database) }
      end
      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") { yield }
      locks
    end

    def assert_sorted_account_locks(locks, subject)
      assert_match(/FROM "users".*ORDER BY "users"\."id" ASC.*FOR NO KEY UPDATE/, locks.first.fetch(:sql))
      assert_equal [ subject.id, @admin.id ].sort, locks.first.fetch(:binds)
      session_lock = locks.index { |query| query.fetch(:sql).include?('FROM "sessions"') }
      assert session_lock, "MFA session must still be locked and checked"
      assert_operator session_lock, :>, 0
    end

    def direct_message
      Current.session = @buyer_session
      conversation = ConversationWorkflow.create!(actor: @buyer, scope_kind: "direct", subject: "Private", recipient: @member)
      MessageWorkflow.publish!(actor: @buyer, conversation:, body: "Private body", idempotency_key: SecureRandom.uuid)
    end

    def moderate(target, action)
      Current.session = @admin_session
      CommunicationModeration.decide!(actor: @admin, target:, action:, reason: "Motivated decision", access_reason: "Case investigation")
    end
end
