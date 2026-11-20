require "base64"
require "json"
require "openssl"
require "uri"
require "twilio-ruby/security/request_validator"

class SmsCallbackProcessor
  class InvalidRequest < StandardError; end
  class InvalidSignature < StandardError; end
  class ConfigurationError < StandardError; end

  QUERY_KEYS = %w[correlation bodySHA256].freeze
  CONTENT_TYPES = %w[application/x-www-form-urlencoded application/json].freeze
  SIGNATURE_ALGORITHMS = %w[HMAC-SHA1 HMAC-SHA256].freeze

  def initialize(auth_token:, account_sid:, messaging_service_sid:, public_callback_url:, hmac_key:)
    valid = auth_token.is_a?(String) && auth_token.present? &&
      account_sid.is_a?(String) && account_sid.match?(/\AAC[0-9a-fA-F]{32}\z/) &&
      messaging_service_sid.is_a?(String) && messaging_service_sid.match?(/\AMG[0-9a-fA-F]{32}\z/) &&
      hmac_key.is_a?(String) && hmac_key.bytesize >= 32
    @base_url = public_callback_url
    validate_base_url!
    raise ConfigurationError unless valid

    @account_sid = account_sid
    @messaging_service_sid = messaging_service_sid
    @hmac_key = hmac_key
    @validator = Twilio::Security::RequestValidator.new(auth_token)
  rescue SmsCallbackUrl::InvalidBaseUrl
    raise ConfigurationError
  end

  def receive!(query_string:, content_type:, raw_body:, form_parameters:, signature:, signature_algorithm: nil)
    if signature_algorithm.present? && (!signature_algorithm.is_a?(String) ||
        !SIGNATURE_ALGORITHMS.include?(signature_algorithm.upcase))
      raise InvalidRequest
    end
    query = parse_query!(query_string, content_type)
    trusted_url = "#{@base_url}?#{query_string}"
    validator_input, payload = callback_payload(content_type, raw_body, form_parameters)
    raise InvalidSignature unless signature.is_a?(String) &&
      @validator.validate(trusted_url, validator_input, signature, signature_algorithm)

    normalized_payload = validate_callback!(payload)
    record_callback!(normalized_payload, query.fetch("correlation"))
  rescue URI::InvalidURIError, JSON::ParserError, ArgumentError
    raise InvalidRequest
  end

  private
    def validate_base_url!
      SmsCallbackUrl.build(public_callback_url: @base_url,
        correlation_token: "x" * 43)
    end

    def parse_query!(query_string, content_type)
      raise InvalidRequest unless query_string.is_a?(String) && query_string.present?

      pairs = URI.decode_www_form(query_string)
      query = pairs.to_h
      raise InvalidRequest unless pairs.length == query.length &&
        query.keys.sort == (content_type == "application/json" ? QUERY_KEYS.sort : [ "correlation" ]) &&
        query.fetch("correlation").match?(/\A[A-Za-z0-9_-]{40,64}\z/)
      if content_type == "application/json"
        raise InvalidRequest unless query.fetch("bodySHA256").match?(/\A[0-9a-f]{64}\z/)
      end
      query
    end

    def callback_payload(content_type, raw_body, form_parameters)
      raise InvalidRequest unless CONTENT_TYPES.include?(content_type)

      if content_type == "application/json"
        raise InvalidRequest unless form_parameters.blank? && raw_body.is_a?(String) && raw_body.bytesize <= 65_536

        payload = JSON.parse(raw_body)
        raise InvalidRequest unless payload.is_a?(Hash) && payload.keys.all? { |key| key.is_a?(String) }
        [ raw_body, payload ]
      else
        raise InvalidRequest unless raw_body.is_a?(String) && raw_body.bytesize <= 65_536
        raise InvalidRequest unless form_parameters.is_a?(Hash) &&
          form_parameters.all? { |key, value| key.is_a?(String) && value.is_a?(String) }

        [ form_parameters, form_parameters ]
      end
    end

    def validate_callback!(payload)
      sid = payload["MessageSid"] || payload["SmsSid"]
      status = payload["MessageStatus"] || payload["SmsStatus"]
      error_code = payload["ErrorCode"]
      destination = payload["To"]
      error_code = error_code.to_s if error_code.is_a?(Integer) && error_code >= 0
      raise InvalidRequest if payload["MessageSid"].present? && payload["SmsSid"].present? &&
        payload["MessageSid"] != payload["SmsSid"]
      raise InvalidRequest if payload["MessageStatus"].present? && payload["SmsStatus"].present? &&
        payload["MessageStatus"] != payload["SmsStatus"]

      valid = payload["AccountSid"] == @account_sid &&
        payload["MessagingServiceSid"] == @messaging_service_sid &&
        sid.is_a?(String) && sid.match?(/\ASM[0-9a-fA-F]{32}\z/) &&
        status.is_a?(String) && status.in?(SmsCallbackInbox::PROVIDER_STATUSES) &&
        (error_code.nil? || error_code.is_a?(String) && error_code.match?(/\A[0-9]{1,10}\z/)) &&
        (destination.nil? || destination.is_a?(String) && destination.match?(/\A\+[1-9][0-9]{7,14}\z/))
      raise InvalidRequest unless valid

      { "MessageSid" => sid, "MessageStatus" => status, "ErrorCode" => error_code, "To" => destination }
    end

    def record_callback!(payload, correlation_token)
      correlation_digest = SmsSecurity.digest(key: @hmac_key, value: correlation_token)
      origin_digest = SmsSecurity.digest(key: @hmac_key, value: JSON.generate([ @account_sid, @messaging_service_sid ]))
      safe_fields = payload.except("To").merge("to_digest" => (SmsSecurity.digest(key: @hmac_key, value: payload["To"]) if payload["To"]),
        "correlation_digest" => correlation_digest, "origin_digest" => origin_digest).sort.to_h
      event_digest = SmsSecurity.digest(key: @hmac_key, value: JSON.generate(safe_fields))

      SmsCallbackInbox.transaction do
        existing = SmsCallbackInbox.find_by(event_digest:)
        next existing if existing

        attempt = SmsAttempt.lock.find_by(callback_token_digest: correlation_digest, operation: "delivery")
        disposition = attempt ? apply_to_attempt!(attempt, payload) : "unmatched"
        SmsCallbackInbox.create!(
          sms_attempt: attempt, event_digest:, correlation_digest:, origin_digest:,
          provider_reference: payload.fetch("MessageSid"),
          provider_status: payload.fetch("MessageStatus"), error_code: payload["ErrorCode"],
          disposition:, received_at: Time.current
        )
      end
    rescue ActiveRecord::RecordNotUnique
      SmsCallbackInbox.find_by!(event_digest:)
    end

    def apply_to_attempt!(attempt, payload)
      sid = payload.fetch("MessageSid")
      status = payload.fetch("MessageStatus")
      return "contradiction" if attempt.status == "contradiction"

      if payload["To"].present? &&
          SmsSecurity.digest(key: @hmac_key, value: payload["To"]) != attempt.phone_digest
        attempt.update!(status: "contradiction")
        return "contradiction"
      end
      if attempt.provider_reference.present? && attempt.provider_reference != sid
        attempt.update!(status: "contradiction")
        return "contradiction"
      end
      if attempt.status.in?(%w[rejected cancelled reconciled])
        attempt.update!(status: "contradiction")
        return "contradiction"
      end

      previous_rank = SmsAttemptWorkflow::PROVIDER_RANK[attempt.provider_status]
      next_rank = SmsAttemptWorkflow::PROVIDER_RANK[status]
      if previous_rank && next_rank && next_rank < previous_rank
        return "stale"
      end
      if terminal_conflict?(attempt.provider_status, status)
        attempt.update!(status: "contradiction")
        return "contradiction"
      end
      attempt.update!(provider_reference: sid, provider_status: status, status:)
      SmsBudgetLedger.commit!(attempt.sms_budget_reservation) if status == "delivered" &&
        attempt.sms_budget_reservation.status.in?(%w[reserved uncertain])
      "applied"
    end

    def terminal_conflict?(previous, current)
      terminal = %w[delivered undelivered failed canceled]
      terminal.include?(previous) && previous != current
    end
end
