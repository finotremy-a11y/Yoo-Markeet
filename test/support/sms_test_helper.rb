require "base64"
require "digest"
require "json"
require "openssl"
require "securerandom"
require "uri"
require "twilio-ruby/security/request_validator"

module SmsTestHelper
  ACCOUNT_SID = "AC#{"a" * 32}".freeze
  VERIFY_SERVICE_SID = "VA#{"b" * 32}".freeze
  MESSAGING_SERVICE_SID = "MG#{"c" * 32}".freeze
  VERIFICATION_SID = "VE#{"d" * 32}".freeze
  MESSAGE_SID = "SM#{"e" * 32}".freeze
  HMAC_KEY = "offline-test-sms-hmac-key-material-0123456789".freeze
  AUTH_TOKEN = "offline-test-twilio-auth-token".freeze
  CALLBACK_URL = "https://sms.example.test/twilio/sms/status".freeze

  def setup_sms_test
    @user = users(:one)
    @contact = UserPhoneContact.create!(user: @user, phone_number: "+33600000000")
    @budget_period = build_sms_budget_period
    @calls = []
    @response_status = 201
    @response_body = verification_response("pending")
    @before_response = nil
    transport = lambda do |request|
      @calls << request
      @before_response&.call(request)
      [ @response_status, @response_body.to_json ]
    end
    @gateway = TwilioSmsGateway.new(account_sid: ACCOUNT_SID,
      verify_service_sid: VERIFY_SERVICE_SID, messaging_service_sid: MESSAGING_SERVICE_SID,
      offline_transport: transport)
    @workflow = SmsAttemptWorkflow.new(gateway: @gateway, hmac_key: HMAC_KEY,
      public_callback_url: CALLBACK_URL)
    @validator = Twilio::Security::RequestValidator.new(AUTH_TOKEN)
    @callback_processor = build_callback_processor
  end

  def teardown_sms_test
    attempt_ids = SmsAttempt.where(user_id: @user.id).pluck(:id)
    SmsCallbackInbox.where(sms_attempt_id: attempt_ids).delete_all
    SmsDeliveryReconciliationEvent.where(sms_attempt_id: attempt_ids).delete_all
    reservation_ids = SmsBudgetReservation.where(user_id: @user.id).pluck(:id)
    SmsAttempt.where(id: attempt_ids).delete_all
    SmsBudgetReservation.where(id: reservation_ids).delete_all
    period_ids = SmsBudgetReservation.where(user_id: @user.id).pluck(:sms_budget_period_id)
    period_ids << @budget_period.id if @budget_period&.persisted?
    period_ids.uniq!
    SmsBudgetBucket.where(sms_budget_period_id: period_ids).delete_all
    SmsBudgetPeriod.where(id: period_ids).delete_all
    @contact&.destroy! if @contact&.persisted?
    Current.reset
  end

  def build_sms_budget_period(global: 100_000, user: 100_000, number: 100_000, mode: "test", approval_reference: nil)
    SmsBudgetPeriod.create!(
      period_key: "test-#{SecureRandom.hex(6)}", currency: "USD", unit_exponent: 2, mode:,
      starts_at: 1.hour.ago, ends_at: 1.hour.from_now,
      global_limit_units: global, user_limit_units: user, number_limit_units: number,
      approval_reference:
    )
  end

  def verification_response(status)
    { sid: VERIFICATION_SID, account_sid: ACCOUNT_SID, service_sid: VERIFY_SERVICE_SID, status: }
  end

  def delivery_response(status = "queued", sid: MESSAGE_SID)
    { sid:, account_sid: ACCOUNT_SID, messaging_service_sid: MESSAGING_SERVICE_SID, status: }
  end

  def allow_sms_delivery
    @contact.update!(verified_at: Time.current, sms_consent_at: Time.current,
      sms_consent_revision: @contact.revision)
    @contact.reload
  end

  def prepare_sms_delivery(idempotency_key: "delivery-1", body: "Votre commande est prête.")
    @response_body = delivery_response("queued")
    @workflow.prepare_delivery!(actor: @user, contact: @contact, budget_period: @budget_period,
      idempotency_key:, max_cost_units: 25, body:)
  end

  def build_callback_processor
    SmsCallbackProcessor.new(auth_token: AUTH_TOKEN, account_sid: ACCOUNT_SID,
      messaging_service_sid: MESSAGING_SERVICE_SID, public_callback_url: CALLBACK_URL,
      hmac_key: HMAC_KEY)
  end

  def callback_fields(status: "queued", sid: MESSAGE_SID, to: @contact.phone_number, extra: {})
    {
      "AccountSid" => ACCOUNT_SID,
      "MessagingServiceSid" => MESSAGING_SERVICE_SID,
      "MessageSid" => sid,
      "MessageStatus" => status,
      "To" => to
    }.merge(extra)
  end

  def callback_url(token:, body_sha256: nil)
    uri = URI.parse(SmsCallbackUrl.build(public_callback_url: CALLBACK_URL, correlation_token: token))
    if body_sha256
      uri.query = URI.encode_www_form("correlation" => token, "bodySHA256" => body_sha256)
    end
    uri.to_s
  end

  def receive_sms_form_callback(token:, fields:, processor: @callback_processor)
    url = callback_url(token:)
    signature = @validator.build_signature_for(url, fields)
    processor.receive!(query_string: URI.parse(url).query,
      content_type: "application/x-www-form-urlencoded", raw_body: Rack::Utils.build_query(fields),
      form_parameters: fields, signature:)
  end

  def receive_sms_json_callback(token:, fields:, processor: @callback_processor)
    raw_body = JSON.generate(fields)
    body_sha256 = Digest::SHA256.hexdigest(raw_body)
    url = callback_url(token:, body_sha256:)
    signature = @validator.build_signature_for(url, {})
    processor.receive!(query_string: URI.parse(url).query, content_type: "application/json",
      raw_body:, form_parameters: {}, signature:)
  end
end
