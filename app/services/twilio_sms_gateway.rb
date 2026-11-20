require "json"
require "socket"
require "timeout"
require "uri"

class TwilioSmsGateway
  class Disabled < StandardError; end
  class InvalidRequest < StandardError; end
  class Rejected < StandardError; end
  class Uncertain < StandardError; end

  Request = Data.define(:host, :path, :parameters) do
    def inspect = "#<TwilioSmsGateway::Request [FILTERED]>"
    alias_method :to_s, :inspect
  end
  Result = Data.define(:reference, :status)

  VERIFICATION_STATUSES = %w[pending approved canceled max_attempts_reached deleted failed expired].freeze
  MESSAGE_STATUSES = %w[accepted queued sending sent delivered undelivered failed canceled].freeze

  def initialize(account_sid:, verify_service_sid:, messaging_service_sid:, offline_transport: nil)
    @account_sid = account_sid
    @verify_service_sid = verify_service_sid
    @messaging_service_sid = messaging_service_sid
    @offline_transport = offline_transport
  end

  def start_verification(phone_number:)
    ensure_offline!
    validate_sid!(@verify_service_sid, "VA")
    validate_phone!(phone_number)
    exchange(host: "verify.twilio.com",
      path: "/v2/Services/#{@verify_service_sid}/Verifications",
      parameters: { "To" => phone_number, "Channel" => "sms", "Locale" => "fr" },
      prefix: "VE", statuses: %w[pending])
  end

  def check_verification(reference:, code:)
    ensure_offline!
    validate_sid!(@verify_service_sid, "VA")
    validate_sid!(reference, "VE")
    raise InvalidRequest, "invalid_verification_code" unless code.is_a?(String) && code.match?(/\A[0-9]{4,10}\z/)

    exchange(host: "verify.twilio.com",
      path: "/v2/Services/#{@verify_service_sid}/VerificationCheck",
      parameters: { "VerificationSid" => reference, "Code" => code },
      prefix: "VE", statuses: VERIFICATION_STATUSES, expected_reference: reference)
  end

  def send_delivery(phone_number:, body:, callback_url:)
    ensure_offline!
    validate_sid!(@messaging_service_sid, "MG")
    validate_phone!(phone_number)
    validate_callback!(callback_url)
    raise InvalidRequest, "invalid_sms_body" unless body.is_a?(String) && body.present? && body.length <= 1_600

    exchange(host: "api.twilio.com", path: "/2010-04-01/Accounts/#{@account_sid}/Messages.json",
      parameters: { "To" => phone_number, "Body" => body, "MessagingServiceSid" => @messaging_service_sid,
        "StatusCallback" => callback_url },
      prefix: "SM", statuses: MESSAGE_STATUSES)
  end

  private
    def ensure_offline!
      # There is deliberately no HTTP transport or runtime activation switch until client approval.
      raise Disabled, "sms_integration_not_authorized" unless Rails.env.test? && @offline_transport

      validate_sid!(@account_sid, "AC")
    end

    def validate_sid!(value, prefix)
      raise InvalidRequest, "invalid_provider_reference" unless value.is_a?(String) &&
        value.match?(/\A#{prefix}[0-9a-fA-F]{32}\z/)
    end

    def validate_phone!(value)
      raise InvalidRequest, "invalid_phone_number" unless value.is_a?(String) && value.match?(/\A\+[1-9][0-9]{7,14}\z/)
    end

    def validate_callback!(value)
      uri = URI.parse(value)
      query = URI.decode_www_form(uri.query || "")
      correlation = query.to_h["correlation"]
      raise InvalidRequest, "invalid_callback_url" unless uri.is_a?(URI::HTTPS) &&
        uri.host.present? && uri.userinfo.nil? && uri.fragment.nil? &&
        query.length == query.to_h.length && query.map(&:first).all? { |key| key == "correlation" } &&
        (query.empty? || correlation&.match?(/\A[A-Za-z0-9_-]{40,64}\z/))
    rescue URI::InvalidURIError, ArgumentError, TypeError
      raise InvalidRequest, "invalid_callback_url", cause: nil
    end

    def exchange(host:, path:, parameters:, prefix:, statuses:, expected_reference: nil)
      request = Request.new(host:, path:, parameters: parameters.transform_values { |value| value.dup.freeze }.freeze)
      status, body = @offline_transport.call(request)
      raise Rejected, "provider_rejected" if [ 400, 401, 403, 404, 422, 429 ].include?(status)
      raise Uncertain, "provider_outcome_uncertain" unless status.is_a?(Integer) && status.between?(200, 299)
      raise Uncertain, "provider_response_invalid" unless body.is_a?(String) && body.bytesize <= 65_536

      data = JSON.parse(body)
      raise Uncertain, "provider_response_invalid" unless data.is_a?(Hash) &&
        data["sid"].is_a?(String) && data["sid"].match?(/\A#{prefix}[0-9a-fA-F]{32}\z/) &&
        statuses.include?(data["status"]) && (!expected_reference || data["sid"] == expected_reference) &&
        data["account_sid"] == @account_sid &&
        (prefix != "VE" || data["service_sid"] == @verify_service_sid) &&
        (prefix != "SM" || data["messaging_service_sid"] == @messaging_service_sid)

      Result.new(reference: data.fetch("sid"), status: data.fetch("status"))
    rescue JSON::ParserError
      raise Uncertain, "provider_response_invalid", cause: nil
    rescue Timeout::Error, IOError, SocketError, SystemCallError
      raise Uncertain, "provider_outcome_uncertain", cause: nil
    end
end
