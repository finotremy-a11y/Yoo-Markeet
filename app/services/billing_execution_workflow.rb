class BillingExecutionWorkflow
  def self.register_retry!(actor:, predecessor_id:, request_key:, eligibility:, recipient_confirmed:, recipient_digest:)
    BillingEmailLab.send(:require_lab!)
    BillingWorkflow.send(:validate_key!, request_key)
    BillingEmailLab.send(:validate_eligibility!, eligibility, allow_unsupported_issuer: true)
    raise BillingEmailLab::Invalid unless recipient_confirmed == true

    InvoiceDraftWorkflow.send(:with_seller, actor) do |user, shop|
      BillingEmailLab.send(:require_lab!)
      BillingWorkflow.send(:require_locked_session!)
      predecessor = BillingEmailDelivery.lock.find(predecessor_id)
      document = BillingDocument.lock.find(predecessor.billing_document_id)
      raise Pundit::NotAuthorizedError unless BillingDocumentPolicy.new(user, document).retry_simulation?
      if document.kind == "credit"
        raise BillingEmailLab::Invalid unless BillingEmailLab.credit_customer_id!(document:, shop:) == predecessor.professional_customer_id
      end

      InvoiceDraftAccessLock.lock_customer!(shop_id: shop.id, customer_id: predecessor.professional_customer_id, user_id: user.id)
      contact = ProfessionalContact.lock.find_by!(id: predecessor.professional_contact_id, shop_id: shop.id,
        professional_customer_id: predecessor.professional_customer_id, archived_at: nil)
      raise BillingEmailLab::Invalid unless contact.functions.include?("billing") &&
        BillingEmailLab.send(:synthetic_address?, contact.email_address)

      file = BillingDocumentFile.find_by!(id: predecessor.billing_document_file_id, billing_document_id: document.id,
        shop_id: shop.id, kind: "synthetic_original_pdf")
      file.verified_bytes!
      digest = Digest::SHA256.hexdigest(contact.email_address)
      raise BillingEmailLab::Invalid unless recipient_digest.is_a?(String) && recipient_digest == digest
      existing = BillingEmailDelivery.find_by(request_key:)
      if existing
        authorization = BillingExecutionAuthorization.find_by(billing_email_delivery: existing)
        if authorization.nil? && existing.status == "blocked" && existing.correlation_id.nil? &&
            existing.last_error_code&.start_with?("channel:") &&
            BillingEmailChannelEvaluation.exists?(billing_email_delivery: existing, stage: "request", decision: "blocked") &&
            existing.billing_document_id == document.id && existing.billing_document_file_id == file.id &&
            existing.professional_contact_id == contact.id && existing.actor_id == user.id &&
            existing.recipient_digest == digest && existing.eligibility == eligibility.stringify_keys
          next existing
        end
        raise BillingEmailLab::Invalid unless authorization&.predecessor_delivery_id == predecessor.id &&
          existing.billing_document_id == document.id && existing.billing_document_file_id == file.id &&
          existing.professional_contact_id == contact.id && existing.actor_id == user.id &&
          existing.recipient_digest == digest && existing.eligibility == eligibility.stringify_keys &&
          existing.request_session_id == Current.session.id && existing.shop_context_version == Current.session.shop_context_version

        verify!(request: existing, authorization_id: authorization.id)
        next existing
      end

      raise BillingEmailLab::Invalid if BillingExecutionAuthorization.exists?(predecessor_delivery_id: predecessor.id)
      previous = BillingEmailDelivery.where(billing_document_id: document.id).where.not(correlation_id: nil).order(:id).lock.to_a
      raise BillingEmailLab::Invalid unless previous.last&.id == predecessor.id
      credit_history!(document:, previous:, contact_id: contact.id, recipient_digest: digest) if document.kind == "credit"

      decisions = predecessor_evidence_for!(previous)
      assessment = BillingEmailChannelEligibility.assess!(document:, contact:, customer_id: predecessor.professional_customer_id,
        recipient_digest: digest, eligibility:)
      unless assessment.decision == "allowed"
        request = BillingEmailDelivery.create!(shop:, billing_document: document, billing_document_file: file,
          professional_customer_id: predecessor.professional_customer_id, professional_contact: contact, actor: user,
          request_key:, recipient_digest: digest, eligibility: eligibility.stringify_keys,
          status: "blocked", last_error_code: "channel:#{assessment.reason_code}")
        BillingEmailChannelEligibility.record!(delivery: request, stage: "request", assessment:)
        next request
      end

      BillingEmailLab.send(:validate_dates!, eligibility, document:)
      eligibility_decisions = eligibility_decisions_for!(previous, eligibility: eligibility.stringify_keys,
        recipient_digest: digest, contact_id: contact.id)
      request = BillingEmailDelivery.create!(shop:, billing_document: document, billing_document_file: file,
        professional_customer_id: predecessor.professional_customer_id, professional_contact: contact, actor: user,
        request_key:, recipient_digest: digest, eligibility: eligibility.stringify_keys, request_session: Current.session,
        shop_context_version: Current.session.shop_context_version, recipient_confirmed_at: Time.current,
        correlation_id: SecureRandom.uuid)
      BillingEmailChannelEligibility.record!(delivery: request, stage: "request", assessment:)
      authorization = BillingExecutionAuthorization.create!(shop:, billing_document: document,
        billing_email_delivery: request, predecessor_delivery: predecessor)
      decisions.each do |decision|
        BillingExecutionEvidence.create!(shop:, billing_document: document, billing_execution_authorization: authorization,
          billing_email_delivery_id: decision.billing_email_delivery_id, billing_delivery_reconciliation: decision)
      end
      eligibility_decisions.each do |decision|
        BillingExecutionEligibilityEvidence.create!(shop:, billing_document: document, billing_execution_authorization: authorization,
          billing_email_delivery_id: decision.billing_incident.billing_email_delivery_id,
          billing_incident: decision.billing_incident, billing_eligibility_decision: decision)
      end
      BillingLocalSimulation.create!(shop:, billing_document: document, billing_email_delivery: request,
        billing_execution_authorization: authorization)
      BillingEmailEnqueueReservation.create!(shop:, billing_document: document, billing_email_delivery: request,
        billing_execution_authorization: authorization, job_uuid: SecureRandom.uuid)
      request
    end
  end

  def self.verify!(request:, authorization_id:)
    authorization = BillingExecutionAuthorization.find_by(id: authorization_id, billing_email_delivery_id: request.id,
      billing_document_id: request.billing_document_id)
    raise BillingEmailLab::Invalid unless authorization

    document = BillingDocument.lock.find(request.billing_document_id)
    return authorization if !authorization.predecessor_delivery_id && document.kind != "credit"

    previous = BillingEmailDelivery.where(billing_document_id: request.billing_document_id)
      .where.not(correlation_id: nil).where.not(id: request.id).order(:id).lock.to_a
    if document.kind == "credit"
      raise BillingEmailLab::Invalid unless BillingEmailLab.credit_customer_id!(document:, shop: request.shop) == request.professional_customer_id
      credit_history!(document:, previous:, contact_id: request.professional_contact_id, recipient_digest: request.recipient_digest)
    end
    unless authorization.predecessor_delivery_id
      raise BillingEmailLab::Invalid unless previous.empty?

      return authorization
    end
    raise BillingEmailLab::Invalid unless previous.last&.id == authorization.predecessor_delivery_id

    decisions = predecessor_evidence_for!(previous)
    recorded = authorization.billing_execution_evidences.order(:billing_delivery_reconciliation_id)
      .pluck(:billing_delivery_reconciliation_id)
    raise BillingEmailLab::Invalid unless recorded == decisions.map(&:id).sort

    eligibility_decisions = eligibility_decisions_for!(previous, eligibility: request.eligibility,
      recipient_digest: request.recipient_digest, contact_id: request.professional_contact_id)
    recorded_eligibility = authorization.billing_execution_eligibility_evidences.order(:billing_eligibility_decision_id)
      .pluck(:billing_eligibility_decision_id)
    raise BillingEmailLab::Invalid unless recorded_eligibility == eligibility_decisions.map(&:id).sort

    authorization
  end

  def self.credit_history!(document:, previous:, contact_id:, recipient_digest:)
    unlinked = BillingEmailDelivery.where(billing_document_id: document.id, correlation_id: nil)
      .where.not(id: BillingEmailChannelEvaluation.where(stage: "request", decision: "blocked").select(:billing_email_delivery_id))
    raise BillingEmailLab::Invalid if unlinked.exists?

    customer_id = BillingEmailLab.credit_customer_id!(document:, shop: document.shop)
    previous.each_with_index do |delivery, index|
      authorization = BillingExecutionAuthorization.find_by(billing_email_delivery: delivery, billing_document: document)
      raise BillingEmailLab::Invalid unless delivery.professional_customer_id == customer_id &&
        delivery.professional_contact_id == contact_id && delivery.recipient_digest == recipient_digest &&
        delivery.request_session_id.present? &&
        delivery.shop_context_version.present? && delivery.recipient_confirmed_at.present? &&
        delivery.billing_document_file.kind == "synthetic_original_pdf" && authorization &&
        authorization.predecessor_delivery_id == (index.zero? ? nil : previous[index - 1].id)

      next if index.zero?

      linked_ids = authorization.billing_execution_evidences.distinct.pluck(:billing_email_delivery_id).sort
      raise BillingEmailLab::Invalid unless linked_ids == previous.take(index).map(&:id).sort
    end
  end
  private_class_method :credit_history!

  def self.predecessor_evidence_for!(previous)
    if previous.one? && previous.first.eligibility_review_blocked_before_attempt?
      BillingUnattemptedProof.verify!(delivery: previous.first)
      return []
    end

    reconciliations_for!(previous)
  end
  private_class_method :predecessor_evidence_for!

  def self.reconciliations_for!(previous)
    raise BillingEmailLab::Invalid if previous.empty?

    previous.flat_map do |delivery|
      raise BillingEmailLab::Invalid unless delivery.status == "blocked" && delivery.attempted_at.present? &&
        (delivery.last_error_code&.start_with?("revalidation:") ||
          delivery.last_error_code&.start_with?("channel:") &&
            BillingEmailChannelEvaluation.pretransport_blocked?(delivery)) && delivery.resend_email_id.nil? &&
        !delivery.billing_email_delivery_events.exists?

      incidents = BillingIncident.where(billing_email_delivery_id: delivery.id, kind: %w[job_failed delivery_uncertain])
        .order(:id).lock.to_a
      raise BillingEmailLab::Invalid if incidents.empty?

      incidents.map do |incident|
        raise BillingEmailLab::Invalid unless incident.resolved_at.present? &&
          incident.resolution_reason == "delivery_reconciliation_not_sent"

        decision = BillingDeliveryReconciliation.where(billing_incident_id: incident.id, outcome: "not_sent")
          .order(decided_at: :desc, id: :desc).first
        raise BillingEmailLab::Invalid unless decision && decision.decided_at == incident.resolved_at &&
          !BillingDeliveryObservation.where(billing_email_delivery_id: delivery.id)
            .where("id > ?", decision.observation_watermark).exists?

        decision
      end
    end
  end

  def self.eligibility_decisions_for!(previous, eligibility:, recipient_digest:, contact_id:)
    today = Time.current.in_time_zone("Paris").to_date
    previous.filter_map do |delivery|
      incidents = BillingIncident.where(billing_email_delivery_id: delivery.id, kind: "eligibility_expired").order(:id).lock.to_a
      next if incidents.empty?

      raise BillingEmailLab::Invalid unless delivery.professional_contact_id == contact_id
      raise BillingEmailLab::Invalid unless incidents.all? do |incident|
        incident.resolved_at.present? && incident.resolution_reason == "eligibility_review_approved"
      end

      incident = incidents.last
      decision = BillingEligibilityDecision.where(billing_incident_id: incident.id).order(decided_at: :desc, id: :desc).first
      review = decision && BillingEligibilityReview.find_by(id: decision.billing_eligibility_review_id, billing_incident_id: incident.id)
      latest_review_id = BillingEligibilityReview.where(billing_incident_id: incident.id).order(created_at: :desc, id: :desc).pick(:id)
      raise BillingEmailLab::Invalid unless decision&.outcome == "approved" && decision.decided_at == incident.resolved_at &&
        review && review.id == latest_review_id && review.declaration == eligibility &&
        review.recipient_digest.present? && review.recipient_digest == recipient_digest &&
        decision.accounting_evidence_reference.present? && decision.accounting_confirmed_on.present? &&
        decision.accounting_confirmed_on <= today && decision.evidence_obtained_on <= today &&
        (decision.evidence_expires_on.nil? || decision.evidence_expires_on > today)

      BillingEmailLab.send(:validate_eligibility!, review.declaration)
      BillingEmailLab.send(:validate_dates!, review.declaration, document: delivery.billing_document)
      decision
    end
  end
  private_class_method :eligibility_decisions_for!
end
