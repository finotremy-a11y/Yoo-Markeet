require "openssl"

class SmsSecurity
  class ConfigurationError < StandardError; end

  def self.digest(key:, value:)
    raise ConfigurationError unless key.is_a?(String) && key.bytesize >= 32

    OpenSSL::HMAC.hexdigest("SHA256", key, value.to_s)
  end
end
