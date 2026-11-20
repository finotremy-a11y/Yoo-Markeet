require "test_helper"
require_relative "../support/sms_test_helper"
require "timeout"

class SmsAttemptWorkflowTest < ActiveSupport::TestCase
  include SmsTestHelper

  setup { setup_sms_test }
  teardown { teardown_sms_test }

  test "an explicitly requested verification can start before verification and separate delivery consent" do
    prepared = @workflow.prepare_verification!(actor: @user, contact: @contact,
      budget_period: @budget_period, idempotency_key: "verify-start-1", max_cost_units: 30)

    attempt = @workflow.start_verification!(prepared:)

    assert_equal "pending", attempt.status
    assert_equal VERIFICATION_SID, attempt.provider_reference
    assert_nil @contact.reload.verified_at
    assert_nil @contact.sms_consent_at
    assert_equal 1, @calls.size
    assert_equal "committed", attempt.sms_budget_reservation.reload.status
  end

  test "workflow preparation cannot use an injected test transport outside test" do
    original_environment = Rails.env
    Rails.env = "production"

    assert_raises(TwilioSmsGateway::Disabled) do
      @workflow.prepare_verification!(actor: @user, contact: @contact,
        budget_period: @budget_period, idempotency_key: "runtime-blocked", max_cost_units: 1)
    end
    assert_empty @calls
  ensure
    Rails.env = original_environment
  end

  test "verification approval verifies only the current phone revision and does not create consent" do
    start = @workflow.prepare_verification!(actor: @user, contact: @contact,
      budget_period: @budget_period, idempotency_key: "verify-start-2", max_cost_units: 30)
    verification = @workflow.start_verification!(prepared: start)
    @response_body = verification_response("approved")

    attempt = @workflow.check_verification!(actor: @user, contact: @contact,
      verification_attempt: verification, budget_period: @budget_period,
      idempotency_key: "verify-check-2", code: "123456")

    assert_equal "approved", attempt.status
    assert @contact.reload.verified_at
    assert_nil @contact.sms_consent_at
    assert_nil @contact.sms_consent_revision
    assert_equal 2, @calls.size
    assert_equal VERIFICATION_SID, @calls.last.parameters.fetch("VerificationSid")
  end

  test "verification checks share one conservative envelope and an approval cannot be charged twice" do
    prepared = @workflow.prepare_verification!(actor: @user, contact: @contact,
      budget_period: @budget_period, idempotency_key: "verify-envelope", max_cost_units: 30)
    challenge = @workflow.start_verification!(prepared:)

    2.times do |index|
      @response_body = verification_response("pending")
      check = @workflow.check_verification!(actor: @user, contact: @contact,
        verification_attempt: challenge, budget_period: @budget_period,
        idempotency_key: "wrong-code-#{index}", code: "111111")
      assert_equal challenge.sms_budget_reservation_id, check.sms_budget_reservation_id
    end
    @response_body = verification_response("approved")
    @workflow.check_verification!(actor: @user, contact: @contact,
      verification_attempt: challenge, budget_period: @budget_period, idempotency_key: "correct-code", code: "123456")

    assert_raises(SmsAttemptWorkflow::IneligibleContact) do
      @workflow.check_verification!(actor: @user, contact: @contact,
        verification_attempt: challenge.reload, budget_period: @budget_period,
        idempotency_key: "another-code", code: "123456")
    end
    assert_equal 1, SmsBudgetReservation.count
    bucket = SmsBudgetBucket.find_by!(sms_budget_period: @budget_period, scope_kind: "global")
    assert_equal 0, bucket.reserved_units
    assert_equal 30, bucket.committed_units
    assert_equal 4, @calls.size
  end

  test "expired challenges and the sixth code check are rejected before transport" do
    prepared = @workflow.prepare_verification!(actor: @user, contact: @contact,
      budget_period: @budget_period, idempotency_key: "verify-limits", max_cost_units: 30)
    challenge = @workflow.start_verification!(prepared:)
    5.times do |index|
      @workflow.check_verification!(actor: @user, contact: @contact,
        verification_attempt: challenge, budget_period: @budget_period,
        idempotency_key: "code-limit-#{index}", code: "111111")
    end
    assert_raises(SmsAttemptWorkflow::VerificationLimitExceeded) do
      @workflow.check_verification!(actor: @user, contact: @contact,
        verification_attempt: challenge, budget_period: @budget_period, idempotency_key: "code-limit-6", code: "111111")
    end
    assert_equal 6, @calls.size

    challenge.update!(emitted_at: 10.minutes.ago)
    assert_raises(SmsAttemptWorkflow::IneligibleContact) do
      @workflow.check_verification!(actor: @user, contact: @contact,
        verification_attempt: challenge, budget_period: @budget_period, idempotency_key: "expired", code: "111111")
    end
    assert_equal 6, @calls.size
  end

  test "an uncertain verification check blocks further checks and preserves the whole envelope" do
    prepared = @workflow.prepare_verification!(actor: @user, contact: @contact,
      budget_period: @budget_period, idempotency_key: "uncertain-verify", max_cost_units: 30)
    challenge = @workflow.start_verification!(prepared:)
    gateway = TwilioSmsGateway.new(account_sid: ACCOUNT_SID, verify_service_sid: VERIFY_SERVICE_SID,
      messaging_service_sid: MESSAGING_SERVICE_SID, offline_transport: ->(_request) { raise Timeout::Error })
    workflow = SmsAttemptWorkflow.new(gateway:, hmac_key: HMAC_KEY, public_callback_url: CALLBACK_URL)

    assert_raises(TwilioSmsGateway::Uncertain) do
      workflow.check_verification!(actor: @user, contact: @contact, verification_attempt: challenge,
        budget_period: @budget_period, idempotency_key: "uncertain-check", code: "111111")
    end
    assert_equal "uncertain", challenge.reload.status
    assert_equal "committed", challenge.sms_budget_reservation.reload.status
    assert_raises(SmsAttemptWorkflow::IneligibleContact) do
      @workflow.check_verification!(actor: @user, contact: @contact, verification_attempt: challenge,
        budget_period: @budget_period, idempotency_key: "after-uncertain", code: "111111")
    end
    assert_equal 1, @calls.size
    assert_equal 30, SmsBudgetBucket.find_by!(sms_budget_period: @budget_period, scope_kind: "global").committed_units
  end

  test "an ineligible user cannot check a challenge" do
    prepared = @workflow.prepare_verification!(actor: @user, contact: @contact,
      budget_period: @budget_period, idempotency_key: "ineligible-verify", max_cost_units: 30)
    challenge = @workflow.start_verification!(prepared:)
    @user.update!(email_verified_at: nil)

    assert_raises(SmsAttemptWorkflow::IneligibleContact) do
      @workflow.check_verification!(actor: @user, contact: @contact, verification_attempt: challenge,
        budget_period: @budget_period, idempotency_key: "ineligible-check", code: "111111")
    end
    assert_equal 1, @calls.size
    assert_equal 1, SmsBudgetReservation.count
  end

  test "verification requests enforce the sliding window and day without charging idempotent repeats" do
    arguments = { actor: @user, contact: @contact, budget_period: @budget_period, max_cost_units: 30 }
    3.times { |index| @workflow.prepare_verification!(**arguments, idempotency_key: "rate-#{index}") }
    @workflow.prepare_verification!(**arguments, idempotency_key: "rate-0")
    assert_raises(SmsAttemptWorkflow::VerificationLimitExceeded) do
      @workflow.prepare_verification!(**arguments, idempotency_key: "rate-blocked")
    end
    SmsAttempt.where(operation: "verification_start").update_all(created_at: 16.minutes.ago)
    2.times { |index| @workflow.prepare_verification!(**arguments, idempotency_key: "daily-#{index}") }
    assert_raises(SmsAttemptWorkflow::VerificationLimitExceeded) do
      @workflow.prepare_verification!(**arguments, idempotency_key: "daily-blocked")
    end
    assert_equal 5, SmsBudgetReservation.count
    assert_empty @calls
  end

  test "a verification check for a replaced phone is rejected before contacting Twilio" do
    prepared = @workflow.prepare_verification!(actor: @user, contact: @contact,
      budget_period: @budget_period, idempotency_key: "verify-start-old", max_cost_units: 30)
    verification = @workflow.start_verification!(prepared:)
    Current.session = @user.sessions.create!
    PhoneContacts.update!(actor: @user, phone_number: "+33700000000")
    calls_before_check = @calls.size

    assert_raises(SmsAttemptWorkflow::IneligibleContact) do
      @workflow.check_verification!(actor: @user, contact: @contact,
        verification_attempt: verification, budget_period: @budget_period,
        idempotency_key: "verify-check-old", code: "123456")
    end

    assert_equal calls_before_check, @calls.size
    assert_nil @contact.reload.verified_at
    assert_nil @contact.sms_consent_at
  end

  test "delivery preparation requires verified current revision and distinct matching consent" do
    assert_raises(SmsAttemptWorkflow::IneligibleContact) { prepare_sms_delivery }
    assert_equal 0, SmsAttempt.count
    assert_equal 0, SmsBudgetReservation.count

    @contact.update!(verified_at: Time.current)
    assert_raises(SmsAttemptWorkflow::IneligibleContact) { prepare_sms_delivery }
    assert_equal 0, SmsAttempt.count

    allow_sms_delivery
    prepared = prepare_sms_delivery
    assert_equal "reserved", prepared.attempt.status
    assert_equal @contact.revision, prepared.attempt.contact_revision
    assert_not_includes prepared.attempt.attributes.keys, "body"
    assert_equal 25, prepared.attempt.sms_budget_reservation.amount_units
  end

  test "revoked consent before the one-time emission cancels safely and releases its unused reserve" do
    allow_sms_delivery
    prepared = prepare_sms_delivery
    @contact.update!(sms_consent_at: nil, sms_consent_revision: nil)

    assert_raises(SmsAttemptWorkflow::IneligibleContact) do
      @workflow.dispatch_delivery!(prepared:, body: "Votre commande est prête.")
    end

    assert_equal "cancelled", prepared.attempt.reload.status
    assert_equal "released", prepared.attempt.sms_budget_reservation.reload.status
    assert_empty @calls
  end

  test "a contact revision change before emission cannot use the old phone or consent" do
    allow_sms_delivery
    prepared = prepare_sms_delivery
    Current.session = @user.sessions.create!

    PhoneContacts.update!(actor: @user, phone_number: "+33700000000")

    assert_raises(SmsAttemptWorkflow::IneligibleContact) do
      @workflow.dispatch_delivery!(prepared:, body: "Votre commande est prête.")
    end

    assert_equal "cancelled", prepared.attempt.reload.status
    assert_equal "released", prepared.attempt.sms_budget_reservation.reload.status
    assert_empty @calls
  end

  test "idempotency and the durable claim permit only one emission" do
    allow_sms_delivery
    prepared = prepare_sms_delivery
    repeated = prepare_sms_delivery
    assert_equal prepared.attempt.id, repeated.attempt.id
    assert_nil repeated.callback_token
    assert_equal 1, SmsBudgetReservation.count

    @workflow.dispatch_delivery!(prepared:, body: "Votre commande est prête.")
    assert_raises(SmsAttemptWorkflow::DuplicateEmission) do
      @workflow.dispatch_delivery!(prepared:, body: "Votre commande est prête.")
    end
    assert_equal 1, @calls.size
    assert_equal "queued", prepared.attempt.reload.status
  end

  test "timeout after possible emission keeps the reserve and cannot be retried" do
    allow_sms_delivery
    prepared = prepare_sms_delivery
    @gateway = TwilioSmsGateway.new(account_sid: ACCOUNT_SID, verify_service_sid: VERIFY_SERVICE_SID,
      messaging_service_sid: MESSAGING_SERVICE_SID, offline_transport: lambda do |_request|
        @calls << :called
        raise Timeout::Error, "synthetic timeout"
      end)
    @workflow = SmsAttemptWorkflow.new(gateway: @gateway, hmac_key: HMAC_KEY,
      public_callback_url: CALLBACK_URL)

    error = assert_raises(TwilioSmsGateway::Uncertain) do
      @workflow.dispatch_delivery!(prepared:, body: "Votre commande est prête.")
    end

    assert_equal "provider_outcome_uncertain", error.message
    assert_equal "uncertain", prepared.attempt.reload.status
    assert_equal "uncertain", prepared.attempt.sms_budget_reservation.reload.status
    assert_equal 25, SmsBudgetBucket.where(scope_kind: "global").sum(:reserved_units)
    assert_equal 1, @calls.size
    assert_raises(SmsAttemptWorkflow::DuplicateEmission) do
      @workflow.dispatch_delivery!(prepared:, body: "Votre commande est prête.")
    end
    assert_equal 1, @calls.size
  end

  test "callback arriving before the API response is correlated by the signed opaque token" do
    allow_sms_delivery
    prepared = prepare_sms_delivery
    @response_body = delivery_response("queued")
    @before_response = lambda do |request|
      token = URI.decode_www_form(URI.parse(request.parameters.fetch("StatusCallback")).query).to_h.fetch("correlation")
      receive_sms_form_callback(token:, fields: callback_fields(status: "delivered"))
    end

    attempt = @workflow.dispatch_delivery!(prepared:, body: "Votre commande est prête.")
    inbox = SmsCallbackInbox.sole

    assert_equal attempt.id, inbox.sms_attempt_id
    assert_equal "applied", inbox.disposition
    assert_equal "delivered", attempt.status
    assert_equal "committed", attempt.sms_budget_reservation.reload.status
    assert_not_includes inbox.attributes.keys, "phone_number"
  end
end
