require "base64"
require "openssl"
require "time"

class BillingResendEvents
  class InvalidSignature < StandardError; end
  class InvalidEvent < StandardError; end
  class Conflict < StandardError; end
  class ConfigurationError < StandardError; end

  MAX_BODY_BYTES = 32.kilobytes
  CLOCK_TOLERANCE = 5.minutes
  IDENTIFIER = /\A[\w-]{1,255}\z/

  def self.receive!(body:, event_id:, timestamp:, signature:, secret:)
    BillingEmailLab.send(:require_lab!)
    verify!(body:, event_id:, timestamp:, signature:, secret:)
    payload = JSON.parse(body)
    raise InvalidEvent unless payload.is_a?(Hash) && BillingEmailDeliveryEvent::TYPES.include?(payload["type"]) &&
      payload["data"].is_a?(Hash) && payload["data"]["tags"].is_a?(Hash)

    correlation = payload["data"]["tags"]["billing_delivery"]
    email_id = payload["data"]["email_id"]
    date = payload["created_at"]
    raise InvalidEvent unless correlation.is_a?(String) && correlation.match?(BillingEmailDelivery::UUID_FORMAT) &&
      email_id.is_a?(String) && email_id.match?(IDENTIFIER) &&
      date.is_a?(String) && date.match?(/(?:Z|[+-]\d\d:\d\d)\z/)

    occurred_at = Time.iso8601(date)
    digest = Digest::SHA256.hexdigest(body)
    target = ActsAsTenant.without_tenant { BillingEmailDelivery.find_by(correlation_id: correlation) }
    raise InvalidEvent unless target

    result = ActsAsTenant.with_tenant(target.shop) do
      BillingEmailDelivery.transaction do
        target.shop.lock!
        delivery = BillingEmailDelivery.lock.find(target.id)
        local_simulation = BillingLocalSimulation.exists?(billing_email_delivery: delivery)
        raise InvalidEvent unless %w[simulating simulated_unknown simulated_accepted].include?(delivery.status) ||
          ((delivery.status == "blocked" || (local_simulation && delivery.status == "pending")) && delivery.correlation_id.present?)
        if delivery.resend_email_id.present? && delivery.resend_email_id != email_id
          observe_conflict!(delivery:, digest:)
          next :conflict
        end

        existing = ActsAsTenant.without_tenant { BillingEmailDeliveryEvent.find_by(provider_event_id: event_id) }
        if existing
          unless existing.billing_email_delivery_id == delivery.id && existing.payload_digest == digest
            observe_conflict!(delivery:, digest:)
            next :conflict
          end

          next existing
        end
        delivery.update!(resend_email_id: email_id) unless delivery.resend_email_id || local_simulation
        event = BillingEmailDeliveryEvent.create!(shop: delivery.shop, billing_email_delivery: delivery, provider_event_id: event_id,
          provider_email_id: email_id, event_type: payload["type"], occurred_at:, payload_digest: digest)
        previous = BillingDeliveryReconciliation.where(billing_email_delivery: delivery, outcome: %w[accepted not_sent])
          .order(decided_at: :desc, id: :desc).first
        if local_simulation || delivery.status == "blocked" || (previous && (previous.outcome == "not_sent" ||
            (previous.outcome == "accepted" && %w[email.failed email.bounced].include?(event.event_type))))
          BillingDeliveryObserver.observe!(delivery:, kind: "delivery_uncertain", source_key: "provider_event:#{event.id}")
        end
        event
      end
    end
    raise Conflict if result == :conflict

    result
  rescue JSON::ParserError, ArgumentError
    raise InvalidEvent
  rescue ActiveRecord::RecordNotUnique
    existing = ActsAsTenant.without_tenant { BillingEmailDeliveryEvent.find_by(provider_event_id: event_id) }
    return existing if existing && target && existing.billing_email_delivery_id == target.id && existing.payload_digest == digest

    ActsAsTenant.with_tenant(target.shop) { observe_conflict!(delivery: target, digest:) } if target
    raise Conflict
  end

  def self.observe_conflict!(delivery:, digest:)
    BillingDeliveryObserver.observe!(delivery:, kind: "delivery_uncertain", source_key: "provider_conflict:#{digest}")
  end
  private_class_method :observe_conflict!

  def self.verify!(body:, event_id:, timestamp:, signature:, secret:)
    raise ConfigurationError unless secret.is_a?(String) && secret.start_with?("whsec_")
    key = Base64.strict_decode64(secret.delete_prefix("whsec_"))
    raise ConfigurationError if key.empty?
    raise InvalidSignature unless body.is_a?(String) && body.bytesize <= MAX_BODY_BYTES &&
      event_id.is_a?(String) && event_id.match?(IDENTIFIER) &&
      timestamp.is_a?(String) && timestamp.match?(/\A\d{1,12}\z/) &&
      signature.is_a?(String) && signature.bytesize <= 4096 &&
      (Time.current.to_i - timestamp.to_i).abs <= CLOCK_TOLERANCE

    signed = "#{event_id}.#{timestamp}.".b + body.b
    expected = Base64.strict_encode64(OpenSSL::HMAC.digest("SHA256", key, signed))
    signatures = signature.split.filter_map { |item| item.delete_prefix("v1,") if item.start_with?("v1,") }
    raise InvalidSignature unless signatures.any? { |candidate| ActiveSupport::SecurityUtils.secure_compare(expected, candidate) }
  rescue ArgumentError
    raise ConfigurationError
  end
  private_class_method :verify!
end
