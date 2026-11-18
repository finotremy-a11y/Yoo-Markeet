require "test_helper"
require_relative "../support/group_order_test_setup"

class MessageNotificationAppTest < ActiveSupport::TestCase
  include GroupOrderTestSetup

  setup { build_group_order_scenario }
  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "group app decisions follow source-time preferences without retroactive alerts or message deletion" do
    Current.session = @buyer_session
    conversation = ConversationWorkflow.create!(actor: @buyer, scope_kind: "group", subject: "Group", shop: @shop, group: @group)
    first = publish(conversation, "default-off")
    suppressed = MessageNotification.find_by!(message: first, recipient: @member)
    assert_equal "suppressed", suppressed.app_status
    assert_not PersonalNotification.exists?(message_notification: suppressed)
    assert MessagePolicy.new(@member, first).show?
    assert_equal "pending", suppressed.status

    Current.session = @member_session
    NotificationPreferences.update!(actor: @member, category: "group_announcements", channel: "app", enabled: true)
    PersonalNotificationProjectionJob.perform_now
    assert_equal "suppressed", suppressed.reload.app_status
    assert_not PersonalNotification.exists?(message_notification: suppressed)

    second = publish(conversation, "opted-in")
    delivered = MessageNotification.find_by!(message: second, recipient: @member)
    assert_equal "delivered", delivered.app_status
    assert PersonalNotification.exists?(message_notification: delivered)
    Current.session = @member_session
    NotificationPreferences.update!(actor: @member, category: "group_announcements", channel: "app", enabled: false)
    third = publish(conversation, "opted-out")
    last = MessageNotification.find_by!(message: third, recipient: @member)
    assert_equal "suppressed", last.app_status
    assert_not PersonalNotification.exists?(message_notification: last)
    [ first, second, third ].each { |message| assert MessagePolicy.new(@member, message).show? }
    assert_no_difference "PersonalNotification.count" do
      PersonalNotificationProjectionJob.perform_now
      PersonalNotificationProjectionJob.perform_now
    end
  end

  test "direct and attachment failure app alerts do not use group optional preferences" do
    Current.session = @buyer_session
    conversation = ConversationWorkflow.create!(actor: @buyer, scope_kind: "direct", subject: "Direct", recipient: @member)
    message = publish(conversation, "direct")
    source = MessageNotification.find_by!(message:, recipient: @member)
    assert_equal "delivered", source.app_status
    assert PersonalNotification.exists?(message_notification: source)
    failed = conversation.messages.create!(author: @buyer, body: "Failed attachment",
      status: "awaiting_text_confirmation", idempotency_key: "failed")
    failure = MessageNotification.record_attachment_failure!(failed)
    assert_equal "delivered", failure.app_status
    assert PersonalNotification.exists?(message_notification: failure, kind: "attachment_failure")
  end

  private
    def publish(conversation, key)
      Current.session = @buyer_session
      MessageWorkflow.publish!(actor: @buyer, conversation:, body: key, idempotency_key: key)
    end
end
