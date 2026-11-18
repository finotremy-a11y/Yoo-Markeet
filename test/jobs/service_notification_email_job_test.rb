require "test_helper"

class ServiceNotificationEmailJobTest < ActiveJob::TestCase
  include ActionMailer::TestHelper

  test "password security email ignores optional preferences and is not duplicated on replay" do
    user = users(:one)
    user.update!(service_email_notifications: false, secondary_email_address: "essential-secondary@example.com",
      secondary_email_verified_at: Time.current)
    event = ServiceNotificationEvent.record_account!(user:, kind: "password_changed", event_key: "security:password:one")
    assert PersonalNotification.exists?(user:, kind: "security", service_notification_event: event)
    assert_emails 1 do
      ServiceNotificationEmailJob.perform_now(event.id)
      ServiceNotificationEmailJob.perform_now(event.id)
    end
    assert_equal "sent", event.reload.email_status
    assert_equal [ user.email_address, user.secondary_email_address ], ActionMailer::Base.deliveries.last.to
  end

  test "ambiguous security mail failure is visible and never automatically retried" do
    event = ServiceNotificationEvent.record_account!(user: users(:one), kind: "password_changed", event_key: "security:password:unknown")
    failure = Object.new
    failure.define_singleton_method(:deliver_now) { raise IOError, "private transport detail" }
    original = ServiceNotificationMailer.method(:password_changed)
    begin
      ServiceNotificationMailer.define_singleton_method(:password_changed) { |_addresses| failure }
      ServiceNotificationEmailJob.perform_now(event.id)
    ensure
      ServiceNotificationMailer.define_singleton_method(:password_changed, original)
    end
    assert_equal "unknown", event.reload.email_status
    assert_equal "IOError", event.last_error_code
    assert_no_emails { ServiceNotificationEmailJob.perform_now(event.id) }
  end

  test "password security event and job disappear on rollback" do
    assert_no_enqueued_jobs(only: ServiceNotificationEmailJob) do
      assert_no_difference [ "ServiceNotificationEvent.count", "PersonalNotification.count" ] do
        ServiceNotificationEvent.transaction do
          ServiceNotificationEvent.record_account!(user: users(:one), kind: "password_changed", event_key: "security:rollback")
          raise ActiveRecord::Rollback
        end
      end
    end
  end
end
