require "test_helper"
require_relative "../support/sms_test_helper"
require "timeout"

class SmsDeliveryReconciliationTest < ActiveSupport::TestCase
  include SmsTestHelper

  setup do
    setup_sms_test
    @admin = @user
    @admin.webauthn_credentials.create!(credential_id: "sms-reconcile-key", public_key: "public-key", name: "Ordinateur")
    MfaRecoveryCode.generate_for!(user: @admin)
    PlatformAdminPromotion.call(user: @admin)
    Current.session = @admin.sessions.create!(mfa_verified_at: Time.current, last_activity_at: Time.current)
    allow_sms_delivery
    @prepared = prepare_sms_delivery
    @gateway = TwilioSmsGateway.new(account_sid: ACCOUNT_SID, verify_service_sid: VERIFY_SERVICE_SID,
      messaging_service_sid: MESSAGING_SERVICE_SID, offline_transport: lambda do |_request|
        @calls << :called
        raise Timeout::Error, "synthetic timeout"
      end)
    @workflow = SmsAttemptWorkflow.new(gateway: @gateway, hmac_key: HMAC_KEY,
      public_callback_url: CALLBACK_URL)
    assert_raises(TwilioSmsGateway::Uncertain) do
      @workflow.dispatch_delivery!(prepared: @prepared, body: "Votre commande est prête.")
    end
  end

  teardown { teardown_sms_test }

  test "MFA operator reconciliation requires motive and attestation, audits, and never resends" do
    event = SmsDeliveryReconciliation.call(actor: @admin, attempt: @prepared.attempt,
      action: "confirm_not_charged", reason: "Twilio console checked after timeout",
      access_reason: "Support case SMS-42", attestation: "provider_non_delivery_and_no_charge_confirmed",
      evidence_reference: "provider-case-42")

    assert_equal "confirm_not_charged", event.action
    assert_equal "uncertain", event.previous_status
    assert_equal "reconciled", @prepared.attempt.reload.status
    assert_equal "released", @prepared.attempt.sms_budget_reservation.reload.status
    assert_equal "Support case SMS-42", PlatformAdminAccessLog.sole.reason
    assert_equal event.id, SmsDeliveryReconciliationEvent.sole.id
    assert_equal 1, @calls.size
    assert_raises(SmsAttemptWorkflow::DuplicateEmission) do
      @workflow.dispatch_delivery!(prepared: @prepared, body: "Votre commande est prête.")
    end
    assert_equal 1, @calls.size
  end

  test "operator reconciliation cannot release an uncertain reserve without explicit attestation and evidence" do
    assert_raises(SmsDeliveryReconciliation::InvalidAction) do
      SmsDeliveryReconciliation.call(actor: @admin, attempt: @prepared.attempt,
        action: "confirm_not_charged", reason: "Verified non-delivery", access_reason: "case 43",
        attestation: "", evidence_reference: "")
    end

    assert_equal "uncertain", @prepared.attempt.reload.status
    assert_equal "uncertain", @prepared.attempt.sms_budget_reservation.reload.status
    assert_empty PlatformAdminAccessLog.all
    assert_empty SmsDeliveryReconciliationEvent.all
  end

  test "an ordinary user cannot reconcile an uncertain delivery" do
    ordinary = users(:two)
    Current.session = ordinary.sessions.create!

    assert_raises(Pundit::NotAuthorizedError) do
      SmsDeliveryReconciliation.call(actor: ordinary, attempt: @prepared.attempt,
        action: "confirm_not_charged", reason: "Motive", access_reason: "case 44",
        attestation: "provider_non_delivery_and_no_charge_confirmed", evidence_reference: "case-44")
    end

    assert_equal "uncertain", @prepared.attempt.reload.status
    assert_equal "uncertain", @prepared.attempt.sms_budget_reservation.reload.status
    assert_empty SmsDeliveryReconciliationEvent.all
  end
end
