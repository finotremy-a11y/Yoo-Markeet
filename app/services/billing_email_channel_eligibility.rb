require "digest"

class BillingEmailChannelEligibility
  POLICY_VERSION = "b2b_v4_email_v1"
  V5_POLICY_VERSION = "b2b_v5_email_v1"
  POLICY_VERSIONS = { 4 => POLICY_VERSION, 5 => V5_POLICY_VERSION }.freeze
  DEADLINES = { "micro" => Date.new(2027, 9, 1), "sme" => Date.new(2027, 9, 1),
    "large" => Date.new(2026, 9, 1), "eti" => Date.new(2026, 9, 1) }.freeze
  Assessment = Struct.new(:decision, :reason_code, :consent_event, :deadline, :evaluated_at, :recipient_digest,
    :policy_version, keyword_init: true)

  class Unavailable < StandardError; end

  def self.assess!(document:, contact:, customer_id:, recipient_digest:, eligibility:)
    BillingEmailConsentWorkflow.require_test_guard!
    evaluated_at = Time.current
    today = evaluated_at.in_time_zone("Paris").to_date
    legal_snapshot = document.legal_snapshot
    snapshot_version = legal_snapshot.is_a?(Hash) ? legal_snapshot["version"] : nil
    policy_version = POLICY_VERSIONS[snapshot_version] || POLICY_VERSION
    BillingEmailLab.send(:validate_eligibility!, eligibility, allow_unsupported_issuer: true)
    if document.kind == "credit" &&
        BillingEmailLab.credit_customer_id!(document:, shop: document.shop) != customer_id
      return Assessment.new(decision: "blocked", reason_code: "entity_changed", consent_event: nil,
        deadline: nil, evaluated_at:, recipient_digest:, policy_version:)
    end
    digest = Digest::SHA256.hexdigest(contact.email_address)
    latest = BillingEmailConsentEvent.latest_for(shop_id: document.shop_id, customer_id:,
      contact_id: contact.id, recipient_digest:, document_kind: document.kind)
    deadline = DEADLINES[eligibility.stringify_keys["issuer_category"]]
    reason = if !POLICY_VERSIONS.key?(snapshot_version) || !%w[invoice credit].include?(document.kind)
      "document_scope_unsupported"
    elsif snapshot_version == 5 && !customer_identity_sufficient?(legal_snapshot["customer"])
      "customer_identity_insufficient"
    elsif snapshot_version == 5 && (proof_reason = delivery_proof_failure(document:))
      proof_reason
    elsif contact.professional_customer_id != customer_id || document.kind == "invoice" &&
        document.invoice_draft.professional_customer_id != customer_id
      "entity_changed"
    elsif contact.archived_at.present? || !contact.functions.include?("billing") ||
        !BillingEmailLab.send(:synthetic_address?, contact.email_address)
      "recipient_unavailable"
    elsif digest != recipient_digest
      "recipient_changed"
    elsif deadline.nil?
      "issuer_category_unknown"
    elsif today >= deadline || document.issued_on >= deadline
      "issuer_deadline_reached"
    elsif Date.iso8601(eligibility.stringify_keys.fetch("review_on")) <= today
      "eligibility_expired"
    elsif Date.iso8601(eligibility.stringify_keys.fetch("review_on")) >= deadline
      "eligibility_deadline_exceeded"
    elsif latest.nil?
      "consent_missing"
    elsif latest.event_type == "withdrawn"
      "consent_withdrawn"
    elsif latest.validity_kind == "expires" && latest.valid_until <= evaluated_at
      "consent_expired"
    elsif !latest.evidence_reference.start_with?("TEST:") || !latest.consent_text_version.start_with?("TEST:")
      "consent_evidence_unverified"
    end
    Assessment.new(decision: reason ? "blocked" : "allowed", reason_code: reason, consent_event: latest,
      deadline:, evaluated_at:, recipient_digest:, policy_version:)
  rescue BillingEmailLab::Invalid, Date::Error, KeyError
    Assessment.new(decision: "blocked", reason_code: "eligibility_invalid", consent_event: nil,
      deadline: nil, evaluated_at: Time.current, recipient_digest:, policy_version: policy_version || POLICY_VERSION)
  end

  def self.customer_identity_sufficient?(identity)
    return false unless identity.is_a?(Hash)

    customer = identity.stringify_keys
    %w[name address billing_address].all? do |field|
      customer[field].is_a?(String) && customer[field].valid_encoding? && customer[field].strip.present?
    end && customer["siren"].is_a?(String) && customer["siren"].match?(/\A\d{9}\z/)
  end
  private_class_method :customer_identity_sufficient?

  def self.delivery_proof_failure(document:)
    source_document = if document.kind == "credit"
      BillingDocument.find_by(id: document.original_invoice_id, shop_id: document.shop_id, kind: "invoice")
    else
      document
    end
    return "delivery_proof_unverified" unless source_document

    source_legal = source_document.legal_snapshot
    legal = document.legal_snapshot
    if document.kind == "credit" &&
        (!source_legal.is_a?(Hash) || source_legal["version"] != 5 ||
          legal.except("confirmed_by_id", "confirmed_at", "credit_intention") !=
            source_legal.except("confirmed_by_id", "confirmed_at"))
      return "source_mismatch"
    end

    source_ids = BillingDocumentDelivery.where(shop_id: document.shop_id, billing_document_id: source_document.id)
      .order(:delivery_note_id).pluck(:delivery_note_id)
    return "delivery_proof_unverified" if source_ids.empty? || source_ids.uniq != source_ids

    notes = DeliveryNote.where(shop_id: document.shop_id, id: source_ids).order(:id)
      .lock("FOR UPDATE NOWAIT").to_a
    return "delivery_proof_unverified" unless notes.size == source_ids.size

    deliveries = legal.dig("operation", "deliveries")
    snapshot_deliveries = source_document.snapshot["deliveries"] if source_document.snapshot.is_a?(Hash)
    unless deliveries.is_a?(Array) && snapshot_deliveries.is_a?(Array) &&
        deliveries.all? { |entry| entry.is_a?(Hash) } && snapshot_deliveries.all? { |entry| entry.is_a?(Hash) } &&
        deliveries.map { |entry| [ entry.fetch("note_id"), entry.fetch("delivered_at") ] }.sort ==
          snapshot_deliveries.map { |entry| [ entry.fetch("note_id"), entry.fetch("delivered_at") ] }.sort
      return "source_mismatch"
    end

    BillingWorkflow.send(:verify_delivery_proofs!, notes:, deliveries:)
    nil
  rescue BillingWorkflow::Invalid => error
    error.code.to_s
  rescue ActiveRecord::RecordNotFound, KeyError, TypeError, ArgumentError
    "delivery_proof_unverified"
  end
  private_class_method :delivery_proof_failure

  def self.record!(delivery:, stage:, assessment:)
    BillingEmailConsentWorkflow.require_test_guard!
    raise Unavailable unless %w[request pre_transport].include?(stage) && POLICY_VERSIONS.value?(assessment.policy_version)

    attributes = {
      shop_id: delivery.shop_id,
      billing_document_id: delivery.billing_document_id,
      billing_email_delivery_id: delivery.id,
      professional_customer_id: delivery.professional_customer_id,
      professional_contact_id: delivery.professional_contact_id,
      billing_email_consent_event_id: assessment.consent_event&.id,
      recipient_digest: assessment.recipient_digest,
      stage:,
      decision: assessment.decision,
      reason_code: assessment.reason_code,
      policy_version: assessment.policy_version,
      issuer_deadline_on: assessment.deadline,
      evaluated_at: assessment.evaluated_at
    }
    existing = BillingEmailChannelEvaluation.find_by(billing_email_delivery: delivery, stage:)
    return existing if existing && attributes.except(:evaluated_at).all? { |key, value| existing.public_send(key) == value }
    raise Unavailable if existing

    BillingEmailChannelEvaluation.create!(**attributes)
  end

  def self.evaluate!(delivery:, stage:, actor:, shop:)
    BillingEmailConsentWorkflow.require_test_guard!
    raise Unavailable unless ActsAsTenant.current_tenant&.id == shop.id && Current.session&.user_id == actor.id

    request = BillingEmailDelivery.lock.find_by!(id: delivery.id, shop_id: shop.id)
    document = BillingDocument.lock.find_by!(id: request.billing_document_id, shop_id: shop.id)
    permitted = document.kind == "credit" ? BillingDocumentPolicy.new(actor, document).retry_simulation? :
      BillingDocumentPolicy.new(actor, document).email?
    raise Pundit::NotAuthorizedError unless permitted

    contact = ProfessionalContact.lock.find_by!(id: request.professional_contact_id, shop_id: shop.id,
      professional_customer_id: request.professional_customer_id)
    assessment = assess!(document:, contact:, customer_id: request.professional_customer_id,
      recipient_digest: request.recipient_digest, eligibility: request.eligibility)
    record!(delivery: request, stage:, assessment:)
  end
end
