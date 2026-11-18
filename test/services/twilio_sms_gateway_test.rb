require "test_helper"

class TwilioSmsGatewayTest < ActiveSupport::TestCase
  setup do
    @account_sid = "AC#{"a" * 32}"
    @verify_sid = "VA#{"b" * 32}"
    @messaging_sid = "MG#{"c" * 32}"
    @verification_sid = "VE#{"d" * 32}"
    @message_sid = "SM#{"e" * 32}"
    @requests = []
    @response_status = 201
    @response = verification_response("pending")
    @transport = lambda do |request|
      @requests << request
      [ @response_status, @response.to_json ]
    end
  end

  test "every operation stays disabled without an offline test transport" do
    client = gateway(transport: nil)
    assert_raises(TwilioSmsGateway::Disabled) { client.start_verification(phone_number: "+33600000000") }
    assert_raises(TwilioSmsGateway::Disabled) { client.check_verification(reference: @verification_sid, code: "123456") }
    assert_raises(TwilioSmsGateway::Disabled) { client.send_delivery(**delivery_attributes) }
    assert_empty @requests
    assert_not CommunicationLimits.sms_enabled?
  end

  test "an injected transport cannot enable sends outside the test environment" do
    original = Rails.env
    Rails.env = "production"
    assert_raises(TwilioSmsGateway::Disabled) { gateway.send_delivery(**delivery_attributes) }
    assert_empty @requests
  ensure
    Rails.env = original
  end

  test "verification contracts force SMS and French locale and check by opaque reference" do
    client = gateway
    result = client.start_verification(phone_number: "+33600000000")
    assert_equal "pending", result.status
    request = @requests.sole
    assert_equal "verify.twilio.com", request.host
    assert_equal "/v2/Services/#{@verify_sid}/Verifications", request.path
    assert_equal({ "To" => "+33600000000", "Channel" => "sms", "Locale" => "fr" }, request.parameters)
    assert_not_includes request.inspect, "+33600000000"
    assert_not_includes request.to_s, "+33600000000"
    assert request.parameters.frozen?

    @response = verification_response("pending")
    result = client.check_verification(reference: @verification_sid, code: "123456")
    assert_equal "pending", result.status
    assert_equal({ "VerificationSid" => @verification_sid, "Code" => "123456" }, @requests.last.parameters)
    assert_equal "/v2/Services/#{@verify_sid}/VerificationCheck", @requests.last.path
    @response = verification_response("approved")
    assert_equal "approved", client.check_verification(reference: @verification_sid, code: "123456").status
  end

  test "queued delivery is not reported as delivered and response PII is discarded" do
    @response = { sid: @message_sid, account_sid: @account_sid, messaging_service_sid: @messaging_sid, status: "queued",
      to: "+33600000000", body: "private-message" }
    result = gateway.send_delivery(**delivery_attributes)
    assert_equal "queued", result.status
    assert_equal @message_sid, result.reference
    assert_not_includes result.inspect, "private-message"
    request = @requests.sole
    assert_equal "api.twilio.com", request.host
    assert_equal "/2010-04-01/Accounts/#{@account_sid}/Messages.json", request.path
    assert_equal @messaging_sid, request.parameters.fetch("MessagingServiceSid")
    assert_equal delivery_attributes.fetch(:callback_url), request.parameters.fetch("StatusCallback")
    assert_not_includes request.inspect, "+33600000000"

    @response[:messaging_service_sid] = "MG#{"f" * 32}"
    assert_raises(TwilioSmsGateway::Uncertain) { gateway.send_delivery(**delivery_attributes) }
  end

  test "invalid references numbers codes and callback URLs never reach the transport" do
    client = gateway
    assert_raises(TwilioSmsGateway::InvalidRequest) { client.start_verification(phone_number: "0600000000") }
    assert_raises(TwilioSmsGateway::InvalidRequest) { client.check_verification(reference: "../secret", code: "123456") }
    assert_raises(TwilioSmsGateway::InvalidRequest) { client.check_verification(reference: @verification_sid, code: "123456&To=other") }
    [ "", "a" * 1_601 ].each do |body|
      assert_raises(TwilioSmsGateway::InvalidRequest) { client.send_delivery(**delivery_attributes.merge(body:)) }
    end
    [ "http://example.test/status", "https://user:secret@example.test/status",
      "https://example.test/status?phone=private", "https://example.test/status#secret", nil, 12 ].each do |url|
      assert_raises(TwilioSmsGateway::InvalidRequest) { client.send_delivery(**delivery_attributes.merge(callback_url: url)) }
    end
    @account_sid = "AC/invalid"
    assert_raises(TwilioSmsGateway::InvalidRequest) { gateway.start_verification(phone_number: "+33600000000") }
    assert_empty @requests
  end

  test "rejections and uncertain outcomes are explicit sanitized and never retried" do
    [ 400, 401, 403, 404, 422, 429 ].each do |status|
      @response_status = status
      assert_raises(TwilioSmsGateway::Rejected) { gateway.start_verification(phone_number: "+33600000000") }
    end
    assert_equal 6, @requests.size
    @response_status = 404
    assert_raises(TwilioSmsGateway::Rejected) { gateway.check_verification(reference: @verification_sid, code: "123456") }
    @response_status = 503
    error = assert_raises(TwilioSmsGateway::Uncertain) { gateway.start_verification(phone_number: "+33600000000") }
    assert_equal "provider_outcome_uncertain", error.message
    assert_equal 8, @requests.size

    client = gateway(transport: ->(_) { raise Timeout::Error, "+33600000000 secret-token" })
    error = assert_raises(TwilioSmsGateway::Uncertain) { client.start_verification(phone_number: "+33600000000") }
    assert_nil error.cause
    assert_not_includes error.full_message, "+33600000000"
    assert_not_includes error.full_message, "secret-token"
  end

  test "malformed responses and mismatched account service or verification do not approve a number" do
    client = gateway
    [ {}, [], verification_response("invented"),
      verification_response("approved").merge(account_sid: "AC#{"f" * 32}"),
      verification_response("approved").merge(service_sid: "VA#{"f" * 32}"),
      verification_response("approved").merge(sid: "VE#{"f" * 32}") ].each do |response|
      @response = response
      assert_raises(TwilioSmsGateway::Uncertain) { client.check_verification(reference: @verification_sid, code: "123456") }
    end
    client = gateway(transport: ->(_) { [ 200, '{"to":"+33600000000", secret-token' ] })
    error = assert_raises(TwilioSmsGateway::Uncertain) { client.start_verification(phone_number: "+33600000000") }
    assert_nil error.cause
    assert_not_includes error.full_message, "+33600000000"
  end

  private
    def gateway(transport: @transport)
      TwilioSmsGateway.new(account_sid: @account_sid, verify_service_sid: @verify_sid,
        messaging_service_sid: @messaging_sid, offline_transport: transport)
    end

    def verification_response(status)
      { sid: @verification_sid, account_sid: @account_sid, service_sid: @verify_sid, status: }
    end

    def delivery_attributes
      { phone_number: "+33600000000", body: "Information de remise disponible dans votre espace.",
        callback_url: "https://example.test/twilio/status" }
    end
end
