require "test_helper"
require_relative "../support/group_order_test_setup"

class PersonalNotificationsControllerTest < ActionDispatch::IntegrationTest
  include GroupOrderTestSetup

  setup do
    @user = users(:one)
    @other = users(:two)
    @event = ServiceNotificationEvent.record_account!(user: @user, kind: "email_change_requested", event_key: "account-private:one")
    @other_event = ServiceNotificationEvent.record_account!(user: @other, kind: "secondary_email_requested", event_key: "account-private:two")
    @notification = PersonalNotification.find_by!(service_notification_event: @event)
    @other_notification = PersonalNotification.find_by!(service_notification_event: @other_event)
    sign_in_as(@user)
  end

  test "inbox is private paginated and uses nonread filter" do
    get personal_notifications_path
    assert_response :success
    assert_equal "private, no-store", response.headers["Cache-Control"]
    assert_select "h2", I18n.t("personal_notifications.events.email_change_requested")
    assert_not_includes response.body, I18n.t("personal_notifications.events.secondary_email_requested")
    assert_not_includes response.body, @event.event_key
    @notification.mark_read!
    get personal_notifications_path(unread: "1")
    assert_response :success
    assert_select "article", count: 0
  end

  test "inbox query count does not grow with the number of notifications" do
    short_list_queries = count_inbox_queries
    assert_select "article", count: 1

    19.times do |index|
      ServiceNotificationEvent.record_account!(user: @user, kind: "email_verification_requested",
        event_key: "load-profile:#{index}")
    end

    full_page_queries = count_inbox_queries
    assert_select "article", count: 20
    assert_equal short_list_queries, full_page_queries
  end

  test "read action only accepts owned notifications and ignores injected attributes" do
    patch personal_notification_path(@other_notification)
    assert_response :not_found
    assert_nil @other_notification.reload.read_at
    patch personal_notification_path(@notification), params: {
      personal_notification: { user_id: @other.id, kind: "billing", source_key: "custom:1", read_at: nil }
    }
    assert_redirected_to personal_notifications_path
    assert @notification.reload.read_at
    assert_equal @user.id, @notification.user_id
    assert_equal "account", @notification.kind
  end

  test "essential attachment failure survives group departure without leaking the revoked conversation" do
    build_group_order_scenario
    Current.session = @buyer_session
    conversation = ConversationWorkflow.create!(actor: @buyer, scope_kind: "group",
      subject: "Revoked private group subject", shop: @shop, group: @group)
    message = conversation.messages.create!(author: @member, body: "Revoked private attachment body",
      status: "awaiting_text_confirmation", idempotency_key: "revoked-scan-failure")
    Current.session = @member_session
    GroupWorkflow.leave!(actor: @member, membership: @group.group_memberships.find_by!(user: @member))
    source = MessageNotification.record_attachment_failure!(message)
    notification = PersonalNotification.find_by!(message_notification: source)
    assert_not MessagePolicy.new(@member, message).show?
    assert PersonalNotificationPolicy.new(@member, notification).update?

    sign_in_as(@member)
    get personal_notifications_path
    assert_response :success
    assert_select "h2", I18n.t("personal_notifications.kinds.attachment_failure")
    assert_not_includes response.body, message.body
    assert_not_includes response.body, conversation.subject
    assert_select "a[href=?]", conversation_path(conversation), count: 0
    patch personal_notification_path(notification)
    assert_redirected_to personal_notifications_path
    assert notification.reload.read_at

    sign_in_as(@outsider)
    get personal_notifications_path
    assert_response :success
    assert_select "h2", text: I18n.t("personal_notifications.kinds.attachment_failure"), count: 0
  ensure
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  private
    def count_inbox_queries
      count = 0
      subscriber = lambda do |_name, _start, _finish, _id, payload|
        count += 1 unless payload[:cached] || %w[SCHEMA TRANSACTION].include?(payload[:name])
      end
      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") { get personal_notifications_path }
      assert_response :success
      count
    end
end
