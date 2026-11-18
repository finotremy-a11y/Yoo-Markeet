require "test_helper"

class ModerationNoticeEmailJobTest < ActiveJob::TestCase
  setup do
    @recipient = User.create!(email_address: "moderation-notice@example.com", password: "password",
      email_verified_at: Time.current, service_email_notifications: false)
    @admin = users(:two)
    @admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Key")
    MfaRecoveryCode.generate_for!(user: @admin)
    PlatformAdminPromotion.call(user: @admin)
    Current.session = @admin.sessions.create!(mfa_verified_at: Time.current)
    @event = CommunicationModeration.decide!(actor: @admin, target: @recipient, action: "suspend_account",
      reason: "Private case contents", access_reason: "Investigate")
    @notice = ModerationNotice.find_by!(communication_moderation_event: @event, recipient: @recipient)
  end

  teardown { Current.reset }

  test "required private decision notice ignores optional settings and reaches suspended account once without case content" do
    assert_difference "ActionMailer::Base.deliveries.size", 1 do
      2.times { ModerationNoticeEmailJob.perform_now(@notice.id) }
    end
    assert_equal "sent", @notice.reload.status
    assert_equal 1, @notice.attempts
    mail = ActionMailer::Base.deliveries.last
    assert_equal [ @recipient.email_address ], mail.to
    assert_includes mail.body.decoded, Rails.application.routes.url_helpers.moderation_review_path(@event)
    assert_not_includes mail.body.decoded, "Private case contents"
  end

  test "ambiguous SMTP result is not blindly retried by duplicate jobs or dispatcher" do
    failure = Object.new
    failure.define_singleton_method(:deliver_now) { raise IOError, "Remote result unknown" }
    original = ModerationNoticeMailer.method(:decision)
    begin
      ModerationNoticeMailer.define_singleton_method(:decision) { |_notice| failure }
      ModerationNoticeEmailJob.perform_now(@notice.id)
    ensure
      ModerationNoticeMailer.define_singleton_method(:decision, original)
    end
    assert_equal "unknown", @notice.reload.status
    assert_no_difference "ActionMailer::Base.deliveries.size" do
      ModerationNoticeEmailJob.perform_now(@notice.id)
      ModerationNoticeDispatchJob.perform_now
    end
    assert_equal 1, @notice.reload.attempts
  end

  test "dispatcher recovers unqueued pending rows and marks interrupted sends uncertain" do
    assert_enqueued_with(job: ModerationNoticeEmailJob, args: [ @notice.id ]) { ModerationNoticeDispatchJob.perform_now }
    @notice.update!(status: "sending", attempted_at: 20.minutes.ago)
    ModerationNoticeDispatchJob.perform_now
    assert_equal "unknown", @notice.reload.status
    assert_equal "InterruptedDelivery", @notice.last_error_code
  end
end
