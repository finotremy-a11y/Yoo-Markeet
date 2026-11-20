require "uri"

class SmsCallbackUrl
  PATH = "/twilio/sms/status".freeze

  class InvalidBaseUrl < StandardError; end

  def self.build(public_callback_url:, correlation_token:)
    uri = URI.parse(public_callback_url)
    valid = uri.is_a?(URI::HTTPS) && uri.host.present? && uri.userinfo.nil? &&
      uri.path == PATH && uri.query.nil? && uri.fragment.nil?
    raise InvalidBaseUrl unless valid && correlation_token.is_a?(String) &&
      correlation_token.match?(/\A[A-Za-z0-9_-]{40,64}\z/)

    uri.query = URI.encode_www_form("correlation" => correlation_token)
    uri.to_s
  rescue URI::InvalidURIError, TypeError
    raise InvalidBaseUrl
  end
end
