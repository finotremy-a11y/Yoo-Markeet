class BillingEligibilityDecisionWorkflow
  class Invalid < StandardError; end

  def self.decide!(actor:, incident_id:, review_id:, request_key:, outcome:, evidence_obtained_on:,
      accounting_evidence_reference:, accounting_confirmed_on:, evidence_expires_on:, attested:, recipient_digest:)
    BillingIncident.require_enabled!
    BillingEmailLab.send(:require_lab!)
    BillingWorkflow.send(:validate_key!, request_key)
    raise Invalid unless attested == true && %w[approved rejected].include?(outcome)
    raise Invalid unless accounting_evidence_reference.is_a?(String) && accounting_evidence_reference.length <= 200

    reference = accounting_evidence_reference.strip.presence
    obtained = BillingEmailLab.send(:parse_date!, evidence_obtained_on)
    confirmed = accounting_confirmed_on.present? ? BillingEmailLab.send(:parse_date!, accounting_confirmed_on) : nil
    expires = evidence_expires_on.present? ? BillingEmailLab.send(:parse_date!, evidence_expires_on) : nil
    attributes = { outcome:, evidence_obtained_on: obtained, accounting_evidence_reference: reference,
      accounting_confirmed_on: confirmed, evidence_expires_on: expires }

    InvoiceDraftWorkflow.send(:with_seller, actor) do |user, shop|
      BillingIncident.require_enabled!
      BillingEmailLab.send(:require_lab!)
      BillingWorkflow.send(:require_locked_session!)
      raise Pundit::NotAuthorizedError unless shop.user_id == user.id && user.seller? && shop.closed_at.nil?

      incident = BillingIncident.lock.find(incident_id)
      raise Invalid unless incident.kind == "eligibility_expired" && incident.billing_email_delivery_id

      delivery = BillingEmailDelivery.lock.find(incident.billing_email_delivery_id)
      document = BillingDocument.lock.find(delivery.billing_document_id)
      raise Pundit::NotAuthorizedError unless BillingDocumentPolicy.new(user, document).retry_simulation?

      review = BillingEligibilityReview.lock.find_by!(id: review_id, billing_incident_id: incident.id)
      existing = BillingEligibilityDecision.find_by(request_key:)
      if existing
        raise Invalid unless existing.actor_id == user.id && existing.billing_eligibility_review_id == review.id &&
          review.recipient_digest == recipient_digest &&
          attributes.all? { |key, value| existing.public_send(key) == value }

        next existing
      end

      today = Time.current.in_time_zone("Paris").to_date
      latest_id = BillingEligibilityReview.where(billing_incident_id: incident.id).order(created_at: :desc, id: :desc).pick(:id)
      raise Invalid unless latest_id == review.id && obtained <= today &&
        (confirmed.nil? || confirmed <= today) && (expires.nil? || expires > today)
      raise Invalid if outcome == "approved" && (reference.nil? || confirmed.nil?)

      BillingRetryEligibility.reviewable!(delivery:, incident:)
      contact = BillingRetryEligibility.contact!(delivery:, user:, shop:)
      raise Invalid unless recipient_digest.is_a?(String) && review.recipient_digest.present? &&
        review.recipient_digest == recipient_digest && recipient_digest == Digest::SHA256.hexdigest(contact.email_address)

      BillingEmailLab.send(:validate_eligibility!, review.declaration)
      BillingEmailLab.send(:validate_dates!, review.declaration, document:)
      decided_at = Time.current
      decision = BillingEligibilityDecision.create!(shop:, billing_incident: incident,
        billing_eligibility_review: review, actor: user, request_key:, decided_at:, **attributes)
      if outcome == "approved"
        incident.update!(resolved_at: decided_at, resolved_by: user, resolution_reason: "eligibility_review_approved")
      end
      decision
    end
  rescue BillingEmailLab::Invalid, ActiveRecord::RecordInvalid
    raise Invalid
  end
end
