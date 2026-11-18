require "test_helper"
require "timeout"

class NotificationEmailReconciliationConcurrencyTest < ActiveJob::TestCase
  include ActionMailer::TestHelper

  self.use_transactional_tests = false

  class InterruptedAfterSend < Exception; end

  setup do
    @admin = User.create!(email_address: "email-reconcile-race-admin@example.test", password: "password",
      email_verified_at: Time.current)
    @admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Key")
    MfaRecoveryCode.generate_for!(user: @admin)
    PlatformAdminPromotion.call(user: @admin)
    @session = @admin.sessions.create!(mfa_verified_at: Time.current)
    @event = ServiceNotificationEvent.record_account!(user: users(:one), kind: "password_changed",
      event_key: "email-reconcile-race")
  end

  teardown do
    Current.reset
    NotificationEmailReconciliationEvent.where(actor: @admin).delete_all if @admin
    PlatformAdminAccessLog.where(actor: @admin).delete_all if @admin
    @event&.delete
    @admin&.sessions&.delete_all
    if @admin
      MfaRecoveryCode.where(user: @admin).delete_all
      @admin.webauthn_credentials.delete_all
      @admin.delete
    end
  end

  test "an attested replay is claimed once and an in-flight job cannot be reconciled" do
    @event.update!(email_status: "unknown", email_attempts: 1)
    entered = Queue.new
    release = Queue.new
    sends = Queue.new
    with_mailer do
      sends << true
      entered << true
      Timeout.timeout(10) { release.pop }
    end
    decide(attempt: 1)
    worker = Thread.new { ServiceNotificationEmailJob.perform_now(@event.id) }
    Timeout.timeout(10) { entered.pop }
    assert_equal "sending", @event.reload.email_status
    assert_empty NotificationEmailSource.new("service").uncertain.where(id: @event.id)
    operator = Thread.new do
      assert_raises(CommunicationDeliveryReconciliation::InvalidAction) { decide(attempt: 2) }
    end
    duplicate = Thread.new { ServiceNotificationEmailJob.perform_now(@event.id) }
    release << true
    [ worker, operator, duplicate ].each { |thread| Timeout.timeout(10) { thread.value } }
    assert_equal 1, sends.size
    assert_equal "sent", @event.reload.email_status
    assert_equal 2, @event.email_attempts
    assert_equal 1, NotificationEmailReconciliationEvent.where(service_notification_event: @event).count
  ensure
    release << true if release
    [ worker, operator, duplicate ].compact.each { |thread| thread.join(12) }
    restore_mailer
  end

  test "worker interruption after emission leaves a durable claim and no automatic resend" do
    with_mailer do |addresses|
      @original.call(addresses).deliver_now
      raise InterruptedAfterSend
    end
    assert_emails(1) do
      assert_raises(InterruptedAfterSend) { ServiceNotificationEmailJob.perform_now(@event.id) }
    end
    assert_equal "sending", @event.reload.email_status
    @event.update!(email_attempted_at: 20.minutes.ago)
    clear_enqueued_jobs
    ServiceNotificationDispatchJob.perform_now
    assert_equal "unknown", @event.reload.email_status
    refute enqueued_jobs.any? { |job| job[:job] == ServiceNotificationEmailJob && job[:args] == [ @event.id ] }
    assert_no_emails { ServiceNotificationEmailJob.perform_now(@event.id) }
  ensure
    restore_mailer
  end

  private
    def decide(attempt:)
      Rails.application.executor.wrap do
        Current.session = @session
        CommunicationDeliveryReconciliation.reconcile_notification(actor: @admin,
          source: NotificationEmailSource.new("service"), record: ServiceNotificationEvent.find(@event.id),
          expected_attempt: attempt, action: "replay_confirmed_not_delivered", reason: "Incident 721",
          access_reason: "Investigate incident 721", non_delivery_confirmed: true)
      ensure
        Current.reset
      end
    end

    def with_mailer(&delivery)
      @original = ServiceNotificationMailer.method(:password_changed)
      ServiceNotificationMailer.define_singleton_method(:password_changed) do |addresses|
        Object.new.tap { |result| result.define_singleton_method(:deliver_now) { delivery.call(addresses) } }
      end
    end

    def restore_mailer
      ServiceNotificationMailer.define_singleton_method(:password_changed, @original) if @original
    end
end
