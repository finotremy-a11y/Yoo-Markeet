require "test_helper"

# == Schema Information
#
# Table name: personal_notifications
#
#  id                            :bigint           not null, primary key
#  kind                          :string           not null
#  read_at                       :datetime
#  source_key                    :string           not null
#  created_at                    :datetime         not null
#  updated_at                    :datetime         not null
#  communication_recipient_id    :bigint
#  group_notification_id         :bigint
#  message_notification_id       :bigint
#  moderation_event_id           :bigint
#  order_notification_id         :bigint
#  security_event_id             :bigint
#  service_notification_event_id :bigint
#  user_id                       :bigint           not null
#
# Indexes
#
#  index_personal_notifications_on_communication_recipient_id     (communication_recipient_id)
#  index_personal_notifications_on_group_notification_id          (group_notification_id)
#  index_personal_notifications_on_message_notification_id        (message_notification_id)
#  index_personal_notifications_on_moderation_event_id            (moderation_event_id)
#  index_personal_notifications_on_order_notification_id          (order_notification_id)
#  index_personal_notifications_on_security_event_id              (security_event_id)
#  index_personal_notifications_on_service_notification_event_id  (service_notification_event_id)
#  index_personal_notifications_on_user_id                        (user_id)
#  index_personal_notifications_on_user_id_and_read_at            (user_id,read_at)
#  index_personal_notifications_on_user_id_and_source_key         (user_id,source_key) UNIQUE
#  personal_notifications_inbox                                   (user_id,created_at,id)
#
# Foreign Keys
#
#  fk_rails_...  (communication_recipient_id => communication_recipients.id) ON DELETE => cascade
#  fk_rails_...  (group_notification_id => group_notifications.id) ON DELETE => cascade
#  fk_rails_...  (message_notification_id => message_notifications.id) ON DELETE => cascade
#  fk_rails_...  (moderation_event_id => communication_moderation_events.id) ON DELETE => cascade
#  fk_rails_...  (order_notification_id => order_notifications.id) ON DELETE => cascade
#  fk_rails_...  (security_event_id => security_events.id) ON DELETE => cascade
#  fk_rails_...  (service_notification_event_id => service_notification_events.id) ON DELETE => cascade
#  fk_rails_...  (user_id => users.id) ON DELETE => cascade
#
class PersonalNotificationTest < ActiveSupport::TestCase
  include ActionMailer::TestHelper

  test "account requests have durable identifier-only projections independent of optional settings" do
    user = users(:one)
    user.update!(service_email_notifications: false)
    assert AccountEmailDelivery.reserve!(user:, purpose: "password_reset")
    event = ServiceNotificationEvent.find_by!(user:, kind: "password_reset_requested")
    notification = PersonalNotification.find_by!(user:, source_key: "service_notification_event:#{event.id}")
    assert_equal "security", notification.kind
    assert_equal [ notification.id ], PersonalNotificationPolicy::Scope.new(user, PersonalNotification).resolve.pluck(:id)
    assert_empty PersonalNotificationPolicy::Scope.new(users(:two), PersonalNotification).resolve
    assert_not_includes notification.attributes.keys, "body"
    assert_not_includes notification.attributes.keys, "token"
    AccountEmailDelivery.where(user:).delete_all
    assert notification.reload
    assert notification.source
  end

  test "record is idempotent and rejects untrusted categories sources and mismatched recipients" do
    event = create_event
    key = "service_notification_event:#{event.id}"
    notification = PersonalNotification.find_by!(source_key: key)
    assert_no_difference "PersonalNotification.count" do
      assert_equal notification, PersonalNotification.record!(user: event.user, kind: :account, source_key: key)
    end
    assert_raises(ArgumentError) { PersonalNotification.record!(user: event.user, kind: "promotions", source_key: key) }
    assert_raises(ArgumentError) { PersonalNotification.record!(user: event.user, kind: "account", source_key: "custom:123") }
    assert_raises(ArgumentError) { PersonalNotification.record!(user: event.user, kind: "account", source_key: "service_notification_event:1:private") }
    assert_raises(ActiveRecord::RecordInvalid) do
      PersonalNotification.record!(user: users(:two), kind: "account", source_key: key)
    end
    assert_raises(ArgumentError, ActiveRecord::RecordInvalid) do
      PersonalNotification.record!(user: event.user, kind: "billing", source_key: key)
    end
  end

  test "source transaction rollback leaves no event or notification" do
    assert_no_difference [ "ServiceNotificationEvent.count", "PersonalNotification.count", "AccountEmailDelivery.count" ] do
      AccountEmailDelivery.transaction do
        AccountEmailDelivery.create!(user: users(:one), purpose: "email_change")
        raise ActiveRecord::Rollback
      end
    end
  end

  test "projection recovery never duplicates mail or notices" do
    event = create_event
    PersonalNotification.where(service_notification_event: event).delete_all
    assert_emails 0 do
      assert_difference "PersonalNotification.count", 1 do
        PersonalNotificationProjectionJob.perform_now
      end
      assert_no_difference "PersonalNotification.count" do
        PersonalNotificationProjectionJob.perform_now
      end
    end
  end

  test "read marker is personal idempotent and cannot rewrite the source" do
    notification = PersonalNotification.find_by!(service_notification_event: create_event)
    assert_nil notification.read_at
    notification.mark_read!
    timestamp = notification.read_at
    travel 1.minute do
      notification.mark_read!
      assert_equal timestamp, notification.reload.read_at
    end
    assert_not PersonalNotification.unread.exists?(id: notification.id)
    assert_not PersonalNotificationPolicy.new(users(:two), notification).update?
    assert_not notification.update(kind: "security")
  end

  test "suspended recipient keeps private service history but a closed account does not" do
    event = create_event
    user = event.user
    user.update!(moderation_suspended_at: Time.current)
    assert PersonalNotificationPolicy::Scope.new(user, PersonalNotification).resolve.exists?
    user.update!(account_closed_at: Time.current)
    assert_empty PersonalNotificationPolicy::Scope.new(user, PersonalNotification).resolve
  end

  test "message notices never clone private bodies and disappear from access scopes after revocation" do
    author, recipient = users(:one), users(:two)
    Current.session = author.sessions.create!
    conversation = ConversationWorkflow.create!(actor: author, scope_kind: "direct", subject: "Private subject", recipient:)
    message = MessageWorkflow.publish!(actor: author, conversation:, body: "Never clone this private body", idempotency_key: "private-message")
    source = MessageNotification.find_by!(message:, recipient:)
    notification = PersonalNotification.record!(user: recipient, kind: "message", source_key: "message_notification:#{source.id}")
    assert PersonalNotificationPolicy::Scope.new(recipient, PersonalNotification).resolve.exists?(id: notification.id)
    assert_not_includes notification.attributes.to_json, message.body
    conversation.conversation_participants.find_by!(user: recipient).update!(revoked_at: Time.current)
    assert_not PersonalNotificationPolicy::Scope.new(recipient, PersonalNotification).resolve.exists?(id: notification.id)
    assert_not PersonalNotificationPolicy.new(recipient, notification).update?
    assert PersonalNotification.exists?(id: notification.id)
  ensure
    Current.reset
  end

  private
    def create_event
      ServiceNotificationEvent.record_account!(user: users(:one), kind: "email_change_requested",
        event_key: "account-test:#{SecureRandom.uuid}")
    end
end
