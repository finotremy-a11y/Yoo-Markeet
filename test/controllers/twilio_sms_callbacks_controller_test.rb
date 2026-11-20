require "test_helper"
require_relative "../support/sms_test_helper"

class TwilioSmsCallbacksControllerTest < ActionDispatch::IntegrationTest
  include SmsTestHelper

  setup do
    setup_sms_test
    @environment = %w[TWILIO_AUTH_TOKEN TWILIO_ACCOUNT_SID TWILIO_MESSAGING_SERVICE_SID
      TWILIO_STATUS_CALLBACK_URL SMS_CALLBACK_HMAC_KEY].to_h { |key| [ key, ENV[key] ] }
    ENV["TWILIO_AUTH_TOKEN"] = AUTH_TOKEN
    ENV["TWILIO_ACCOUNT_SID"] = ACCOUNT_SID
    ENV["TWILIO_MESSAGING_SERVICE_SID"] = MESSAGING_SERVICE_SID
    ENV["TWILIO_STATUS_CALLBACK_URL"] = CALLBACK_URL
    ENV["SMS_CALLBACK_HMAC_KEY"] = HMAC_KEY
  end

  teardown do
    @environment&.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
    teardown_sms_test
  end

  test "a signed form callback uses the configured public URL and ignores proxy host and scheme" do
    allow_sms_delivery
    prepared = prepare_sms_delivery
    fields = callback_fields(status: "queued")
    url = callback_url(token: prepared.callback_token)
    signature = @validator.build_signature_for(url, fields)
    path = "/twilio/sms/status?#{URI.parse(url).query}"
    host! "attacker.example.test"

    post path, params: fields, headers: {
      "X-Twilio-Signature" => signature,
      "X-Forwarded-Host" => "proxy-attacker.example.test",
      "X-Forwarded-Proto" => "http"
    }

    assert_response :ok
    assert_equal "queued", prepared.attempt.reload.status
    assert_equal prepared.attempt.id, SmsCallbackInbox.sole.sms_attempt_id
  end

  test "a signature derived from an untrusted forwarded URL is not accepted" do
    token = SecureRandom.urlsafe_base64(32, false)
    fields = callback_fields(status: "queued")
    untrusted_url = "http://attacker.example.test/twilio/sms/status?correlation=#{token}"
    signature = @validator.build_signature_for(untrusted_url, fields)

    post "/twilio/sms/status?correlation=#{token}", params: fields,
      headers: { "X-Twilio-Signature" => signature, "X-Forwarded-Host" => "attacker.example.test" }

    assert_response :forbidden
    assert_empty SmsCallbackInbox.all
  end

  test "Rails parameter filtering hides callback identities secrets and message content" do
    values = {
      "To" => "+33612345678", "from" => "+33987654321", "AccountSid" => ACCOUNT_SID,
      "MessagingServiceSid" => MESSAGING_SERVICE_SID, "MessageSid" => MESSAGE_SID,
      "SmsSid" => MESSAGE_SID, "VerificationSid" => VERIFICATION_SID,
      "X-Twilio-Signature" => "signature-private", "AuthToken" => AUTH_TOKEN,
      "Body" => "private message", "bodySHA256" => "private-body-hash", "correlation" => "private-correlation",
      "total" => "visible-total"
    }
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    output = filter.filter(values).inspect

    values.except("total").each_value { |secret| assert_not_includes output, secret }
    assert_includes output, "visible-total"
  end

  test "callback request logs redact phone numbers message content identifiers and correlation" do
    require "stringio"
    output = StringIO.new
    original_rails_logger = Rails.logger
    original_subscriber_logger = ActiveSupport::LogSubscriber.logger
    original_controller_logger = ActionController::Base.logger
    logger = ActiveSupport::Logger.new(output)
    logger.level = Logger::INFO
    Rails.logger = logger
    ActiveSupport::LogSubscriber.logger = logger
    ActionController::Base.logger = logger

    allow_sms_delivery
    prepared = prepare_sms_delivery
    fields = callback_fields(status: "queued", extra: {
      "From" => "+33987654321", "Body" => "confidential callback body",
      "SmsSid" => MESSAGE_SID, "VerificationSid" => VERIFICATION_SID, "AuthToken" => AUTH_TOKEN
    })
    url = callback_url(token: prepared.callback_token)
    post "/twilio/sms/status?#{URI.parse(url).query}", params: fields,
      headers: { "X-Twilio-Signature" => @validator.build_signature_for(url, fields) }

    assert_response :ok
    logs = output.string
    assert_includes logs, "TwilioSmsCallbacksController"
    assert_includes logs, "[FILTERED]"
    (fields.values + [ prepared.callback_token ]).each do |value|
      next if value == "queued"

      assert_not_includes logs, value
    end
  ensure
    Rails.logger = original_rails_logger
    ActiveSupport::LogSubscriber.logger = original_subscriber_logger
    ActionController::Base.logger = original_controller_logger
  end
end
