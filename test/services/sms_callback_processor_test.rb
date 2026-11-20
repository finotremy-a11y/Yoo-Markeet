require "test_helper"
require_relative "../support/sms_test_helper"

class SmsCallbackProcessorTest < ActiveSupport::TestCase
  include SmsTestHelper

  setup { setup_sms_test }
  teardown { teardown_sms_test }

  test "valid form callbacks are authenticated and store only minimal correlated metadata" do
    allow_sms_delivery
    prepared = prepare_sms_delivery
    fields = callback_fields(status: "queued", extra: { "Body" => "private text" })

    inbox = receive_sms_form_callback(token: prepared.callback_token, fields:)

    assert_equal prepared.attempt.id, inbox.sms_attempt_id
    assert_equal "applied", inbox.disposition
    assert_equal "queued", prepared.attempt.reload.status
    assert_equal 1, SmsCallbackInbox.count
    assert_not_includes inbox.attributes.keys, "To"
    assert_not_includes inbox.attributes.keys, "Body"
    assert_not_includes inbox.attributes.values.compact.join(" "), "+33600000000"
    assert_not_includes inbox.attributes.values.compact.join(" "), "private text"
    assert_not_includes inbox.attributes.values.compact.join(" "), prepared.callback_token
    filtered = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
      .filter("correlation" => prepared.callback_token)
    assert_equal "[FILTERED]", filtered["correlation"]
  end

  test "altered signed form fields are rejected before inbox persistence" do
    allow_sms_delivery
    prepared = prepare_sms_delivery
    fields = callback_fields(status: "queued")
    url = callback_url(token: prepared.callback_token)
    signature = @validator.build_signature_for(url, fields)
    altered = fields.merge("To" => "+33700000000")

    assert_raises(SmsCallbackProcessor::InvalidSignature) do
      @callback_processor.receive!(query_string: URI.parse(url).query,
        content_type: "application/x-www-form-urlencoded", raw_body: Rack::Utils.build_query(altered),
        form_parameters: altered, signature:)
    end
    assert_empty SmsCallbackInbox.all
    assert_equal "reserved", prepared.attempt.reload.status
  end

  test "raw JSON validates its exact body hash and rejects altered bytes" do
    fields = callback_fields(status: "sent")
    raw_body = JSON.generate(fields)
    body_sha256 = Digest::SHA256.hexdigest(raw_body)
    url = callback_url(token: SecureRandom.urlsafe_base64(32, false), body_sha256:)
    query = URI.parse(url).query
    signature = @validator.build_signature_for(url, {})

    inbox = @callback_processor.receive!(query_string: query, content_type: "application/json",
      raw_body:, form_parameters: {}, signature:)

    assert_nil inbox.sms_attempt_id
    assert_equal "unmatched", inbox.disposition
    assert_equal "sent", inbox.provider_status
    assert_equal SmsSecurity.digest(key: HMAC_KEY, value: JSON.generate([ ACCOUNT_SID, MESSAGING_SERVICE_SID ])),
      inbox.origin_digest
    assert_raises(SmsCallbackProcessor::InvalidSignature) do
      @callback_processor.receive!(query_string: query, content_type: "application/json",
        raw_body: raw_body + " ", form_parameters: {}, signature:)
    end
    assert_equal 1, SmsCallbackInbox.count
  end

  test "legacy aliases and integer error codes are normalized before persistence and deduplication" do
    allow_sms_delivery
    prepared = prepare_sms_delivery
    fields = callback_fields(status: "failed")
    fields["SmsSid"] = fields.delete("MessageSid")
    fields["SmsStatus"] = fields.delete("MessageStatus")
    fields["ErrorCode"] = 30007

    inbox = receive_sms_json_callback(token: prepared.callback_token, fields:)
    canonical = callback_fields(status: "failed", extra: { "ErrorCode" => "30007" })
    duplicate = receive_sms_form_callback(token: prepared.callback_token, fields: canonical)

    assert_equal "30007", inbox.error_code
    assert_equal MESSAGE_SID, inbox.provider_reference
    assert_equal "failed", inbox.provider_status
    assert_equal prepared.attempt.id, inbox.sms_attempt_id
    assert_equal inbox.id, duplicate.id
  end

  test "sent and failed callbacks never release the conservative maximum" do
    allow_sms_delivery
    prepared = prepare_sms_delivery
    receive_sms_form_callback(token: prepared.callback_token, fields: callback_fields(status: "sent"))
    receive_sms_form_callback(token: prepared.callback_token, fields: callback_fields(status: "failed"))

    assert_equal "reserved", prepared.attempt.sms_budget_reservation.reload.status
    bucket = SmsBudgetBucket.find_by!(sms_budget_period: @budget_period, scope_kind: "global")
    assert_equal 25, bucket.reserved_units
    assert_equal 0, bucket.committed_units
  end

  test "duplicate callbacks are idempotent and older statuses cannot regress delivery" do
    allow_sms_delivery
    prepared = prepare_sms_delivery

    first = receive_sms_form_callback(token: prepared.callback_token,
      fields: callback_fields(status: "sent"))
    duplicate = receive_sms_form_callback(token: prepared.callback_token,
      fields: callback_fields(status: "sent"))
    delivered = receive_sms_form_callback(token: prepared.callback_token,
      fields: callback_fields(status: "delivered"))
    stale = receive_sms_form_callback(token: prepared.callback_token,
      fields: callback_fields(status: "queued"))

    assert_equal first.id, duplicate.id
    assert_equal "applied", delivered.disposition
    assert_equal "stale", stale.disposition
    assert_equal "delivered", prepared.attempt.reload.status
    assert_equal "committed", prepared.attempt.sms_budget_reservation.reload.status
    assert_equal 3, SmsCallbackInbox.count
  end

  test "opposing terminal callbacks are surfaced as contradictions without releasing budget" do
    allow_sms_delivery
    prepared = prepare_sms_delivery
    receive_sms_form_callback(token: prepared.callback_token,
      fields: callback_fields(status: "delivered"))

    conflict = receive_sms_form_callback(token: prepared.callback_token,
      fields: callback_fields(status: "failed", extra: { "ErrorCode" => "30007" }))

    assert_equal "contradiction", conflict.disposition
    assert_equal "contradiction", prepared.attempt.reload.status
    assert_equal "committed", prepared.attempt.sms_budget_reservation.reload.status
  end

  test "unknown correlations are persisted unmatched and never guessed from a destination number" do
    allow_sms_delivery
    prepared = prepare_sms_delivery
    token = SecureRandom.urlsafe_base64(32, false)

    inbox = receive_sms_form_callback(token:,
      fields: callback_fields(status: "queued", to: "+33600000000"))

    assert_nil inbox.sms_attempt_id
    assert_equal SmsSecurity.digest(key: HMAC_KEY, value: JSON.generate([ ACCOUNT_SID, MESSAGING_SERVICE_SID ])),
      inbox.origin_digest
    assert_equal "unmatched", inbox.disposition
    assert_equal "reserved", prepared.attempt.reload.status
  end

  test "a signed callback with a destination mismatch is associated only by token and surfaced" do
    allow_sms_delivery
    prepared = prepare_sms_delivery

    inbox = receive_sms_form_callback(token: prepared.callback_token,
      fields: callback_fields(status: "delivered", to: "+33700000000"))

    assert_equal prepared.attempt.id, inbox.sms_attempt_id
    assert_equal "contradiction", inbox.disposition
    assert_equal "contradiction", prepared.attempt.reload.status
    assert_equal "reserved", prepared.attempt.sms_budget_reservation.reload.status
  end
end
