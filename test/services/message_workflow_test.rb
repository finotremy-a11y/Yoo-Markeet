require "test_helper"
require_relative "../support/group_order_test_setup"

class MessageWorkflowTest < ActiveSupport::TestCase
  include GroupOrderTestSetup

  setup { build_group_order_scenario }
  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "an obsolete seller context cannot publish a shop message" do
    Current.session = @seller_session
    conversation = ConversationWorkflow.create!(actor: @seller, scope_kind: "shop", shop: @shop,
      recipient: @buyer, subject: "Boutique")
    @seller_session.update!(selected_shop_id: @shop.id, shop_context_version: 2)
    Current.set(shop_context_snapshot: [ @seller_session.id, @shop.id, 1 ]) do
      assert_no_difference [ "Message.count", "MessageNotification.count" ] do
        assert_raises(ShopSelection::StaleContext) { publish(@seller, conversation, "Ancien message", "stale") }
      end
    end
  end

  test "direct conversations need no shop and publication is personal and idempotent" do
    Current.session = @buyer_session
    conversation = ConversationWorkflow.create!(actor: @buyer, scope_kind: "direct", subject: "Private", recipient: @member)
    assert_nil conversation.shop_id
    message = publish(@buyer, conversation, "Private body", "once")
    assert_equal message.id, publish(@buyer, conversation, "Private body", "once").id
    assert_raises(MessageWorkflow::InvalidAction) { publish(@buyer, conversation, "Changed", "once") }
    assert MessagePolicy.new(@member, message).show?
    assert_not ConversationPolicy.new(@outsider, conversation).show?
    assert_not MessagePolicy.new(@outsider, message).show?
    Current.session = @outsider_session
    assert_raises(Pundit::NotAuthorizedError) { publish(@outsider, conversation, "forged", "other") }
    assert_equal 1, Message.count
    assert_equal [ @member.id ], MessageNotification.pluck(:recipient_id)
  end

  test "group messages follow only the current membership period and orders survive departure and reentry" do
    order = submit_group_order(@member)
    Current.session = @buyer_session
    conversation = ConversationWorkflow.create!(actor: @buyer, scope_kind: "group", subject: "Group", shop: @shop, group: @group)
    old = publish(@buyer, conversation, "Before departure", "before")
    assert MessagePolicy.new(@member, old).show?
    Current.session = @member_session
    GroupWorkflow.leave!(actor: @member, membership: @group.group_memberships.find_by!(user: @member))
    after = publish(@buyer, conversation, "After departure", "after")
    assert_not ConversationPolicy.new(@member, conversation).show?
    assert_not MessagePolicy.new(@member, old).show?
    assert_not MessagePolicy.new(@member, after).show?
    Current.session = @buyer_session
    travel 25.hours do
      GroupWorkflow.invite!(actor: @buyer, group: @group, email: @member.email_address, role: "member")
      Current.session = @member_session
      GroupWorkflow.accept_invitation!(actor: @member, token: invitation_token)
      fresh = publish(@buyer, conversation, "After reentry", "fresh")
      assert ConversationPolicy.new(@member, conversation).show?
      assert_not MessagePolicy.new(@member, old).show?
      assert_not MessagePolicy.new(@member, after).show?
      assert MessagePolicy.new(@member, fresh).show?
      assert_equal @member.id, order.reload.user_id
      assert_equal "submitted", order.status
    end
  end

  test "new members cannot read messages predating admission and suspension keeps read only access" do
    Current.session = @buyer_session
    conversation = ConversationWorkflow.create!(actor: @buyer, scope_kind: "group", subject: "Group", shop: @shop, group: @group)
    previous = publish(@buyer, conversation, "Previous", "previous")
    travel 1.second do
      @group.group_memberships.create!(user: @outsider, role: "member", joined_at: Time.current)
      assert_not MessagePolicy.new(@outsider, previous).show?
      recent = publish(@buyer, conversation, "Current", "current")
      assert MessagePolicy.new(@outsider, recent).show?
      @group.update!(status: "suspended", suspended_at: Time.current, suspension_reason: "Incident")
      assert ConversationPolicy.new(@member, conversation.reload).show?
      assert_not ConversationPolicy.new(@member, conversation).update?
      assert_raises(Pundit::NotAuthorizedError) { publish(@buyer, conversation, "Blocked", "blocked") }
    end
  end

  test "message and subject lengths and rolling account context limit are enforced without partial notifications" do
    Current.session = @buyer_session
    assert_raises(ActiveRecord::RecordInvalid) do
      ConversationWorkflow.create!(actor: @buyer, scope_kind: "direct", subject: "x" * 201, recipient: @member)
    end
    conversation = ConversationWorkflow.create!(actor: @buyer, scope_kind: "direct", subject: "x" * 200, recipient: @member)
    assert_raises(ActiveRecord::RecordInvalid) { publish(@buyer, conversation, "x" * 10_001, "long") }
    publish(@buyer, conversation, "x" * 10_000, "max")
    19.times { |index| publish(@buyer, conversation, "Valid", "key-#{index}") }
    assert_no_difference [ "Message.count", "MessageNotification.count" ] do
      assert_raises(MessageWorkflow::LimitExceeded) { publish(@buyer, conversation, "Blocked", "blocked") }
    end
    travel_to Time.current + 3.minutes, with_usec: true do
      assert publish(@buyer, conversation, "Allowed", "allowed").persisted?
    end
  end

  test "direct email defaults on but disabling it leaves messages readable and group emails default off" do
    Current.session = @buyer_session
    conversation = ConversationWorkflow.create!(actor: @buyer, scope_kind: "direct", subject: "Private", recipient: @member)
    message = publish(@buyer, conversation, "Never copy me into email", "one")
    notification = MessageNotification.find_by!(message:)
    assert_difference "ActionMailer::Base.deliveries.size", 1 do
      MessageNotificationEmailJob.perform_now(notification.id)
    end
    assert_not_includes ActionMailer::Base.deliveries.last.body.decoded, message.body
    Current.session = @member_session
    NotificationPreferences.update!(actor: @member, category: "direct_messages", channel: "email", enabled: false)
    second = publish(@buyer, conversation, "Still here", "two")
    notification = MessageNotification.find_by!(message: second)
    assert_no_difference "ActionMailer::Base.deliveries.size" do
      MessageNotificationEmailJob.perform_now(notification.id)
    end
    assert_equal "suppressed", notification.reload.status
    assert MessagePolicy.new(@member, second).show?
    Current.session = @buyer_session
    group_conversation = ConversationWorkflow.create!(actor: @buyer, scope_kind: "group", subject: "Group", shop: @shop, group: @group)
    group_message = publish(@buyer, group_conversation, "No automatic email", "group")
    group_notifications = MessageNotification.where(message: group_message)
    assert_no_difference "ActionMailer::Base.deliveries.size" do
      group_notifications.each { |notice| MessageNotificationEmailJob.perform_now(notice.id) }
    end
    assert_equal [ "suppressed" ], group_notifications.distinct.pluck(:status)
  end

  test "an administrator participant still needs a live MFA session and a recorded reason for every access" do
    admin = User.create!(email_address: "messaging-admin@example.com", password: "password", email_verified_at: Time.current)
    admin.update_columns(platform_admin: true)
    Current.session = @buyer_session
    conversation = ConversationWorkflow.create!(actor: @buyer, scope_kind: "support", subject: "Help")
    Current.session = admin.sessions.create!
    assert_raises(SecurityError) { ConversationAccess.authorize!(actor: admin, conversation:, reason: "Support") }
    Current.session.update!(mfa_verified_at: Time.current)
    assert_raises(Pundit::NotAuthorizedError) { ConversationAccess.authorize!(actor: admin, conversation:) }
    assert_difference "PlatformAdminAccessLog.count", 2 do
      2.times { ConversationAccess.authorize!(actor: admin, conversation:, reason: "Support") }
    end
    other = ConversationWorkflow.create!(actor: admin, scope_kind: "direct", subject: "Other", recipient: @outsider, access_reason: "Support")
    assert_not ConversationPolicy.new(@buyer, other).show?
  end

  private
    def publish(user, conversation, body, key)
      Current.session = session_for(user)
      MessageWorkflow.publish!(actor: user, conversation:, body:, idempotency_key: key)
    end
end
