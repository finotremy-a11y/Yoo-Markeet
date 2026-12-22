require "digest"

class BillingEmailConsentWorkflow
  class Unavailable < StandardError; end
  class Invalid < StandardError; end

  def self.grant!(actor:, customer_id:, contact_id:, scope:, evidence_reference:, consent_text_version:,
    evidence_verified_by:, consented_at:, validity_kind:, valid_until: nil, request_key:)
    require_test_guard!
    BillingWorkflow.send(:validate_key!, request_key)
    raise Invalid unless BillingEmailConsentEvent::SCOPES.include?(scope)
    raise Invalid unless evidence_reference.is_a?(String) && evidence_reference.start_with?("TEST:") &&
      consent_text_version.is_a?(String) && consent_text_version.start_with?("TEST:") &&
      consented_at.respond_to?(:to_time) && consented_at <= Time.current

    InvoiceDraftWorkflow.send(:with_seller, actor) do |user, shop|
      contact = ProfessionalContact.lock.find_by!(id: contact_id, shop_id: shop.id,
        professional_customer_id: customer_id)
      raise Invalid unless contact.functions.include?("billing") && BillingEmailLab.send(:synthetic_address?, contact.email_address)
      verified_user = User.find(evidence_verified_by.id)
      attributes = { shop:, professional_customer_id: customer_id, professional_contact: contact,
        recipient_digest: Digest::SHA256.hexdigest(contact.email_address), document_scope: scope,
        event_type: "granted", effective_at: consented_at, consented_at:, validity_kind:, valid_until:,
        consent_text_version:, evidence_reference:, evidence_verified_at: Time.current,
        evidence_verified_by: verified_user, recorded_by: user }
      existing = BillingEmailConsentEvent.find_by(shop:, request_key:)
      comparable = attributes.except(:evidence_verified_at)
      next existing if existing && comparable.all? { |key, value| existing.public_send(key) == value }
      raise Invalid if existing

      BillingEmailConsentEvent.create!(**attributes, request_key:)
    end
  end

  def self.withdraw!(actor:, customer_id:, contact_id:, recipient_digest:, scope:, request_key:)
    require_test_guard!
    BillingWorkflow.send(:validate_key!, request_key)
    raise Invalid unless BillingEmailConsentEvent::SCOPES.include?(scope) &&
      recipient_digest.is_a?(String) && recipient_digest.match?(/\A[0-9a-f]{64}\z/)

    InvoiceDraftWorkflow.send(:with_seller, actor) do |user, shop|
      contact = ProfessionalContact.lock.find_by!(id: contact_id, shop_id: shop.id,
        professional_customer_id: customer_id)
      attributes = { shop:, professional_customer_id: customer_id, professional_contact: contact,
        recipient_digest:, document_scope: scope, event_type: "withdrawn", effective_at: Time.current, recorded_by: user }
      existing = BillingEmailConsentEvent.find_by(shop:, request_key:)
      next existing if existing && attributes.except(:effective_at).all? { |key, value| existing.public_send(key) == value }
      raise Invalid if existing

      BillingEmailConsentEvent.create!(**attributes, request_key:)
    end
  end

  def self.require_test_guard!
    raise Unavailable unless BillingEmailLab.enabled?
  end
end
