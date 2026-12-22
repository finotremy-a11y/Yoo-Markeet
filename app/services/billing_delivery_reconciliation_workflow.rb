class BillingDeliveryReconciliationWorkflow
  class Invalid < StandardError; end

  def self.decide!(actor:, incident_id:, request_key:, outcome:, event_id:, evidence_reference:, attested:)
    BillingIncident.require_enabled!
    BillingEmailLab.send(:require_lab!)
    BillingWorkflow.send(:validate_key!, request_key)
    raise Invalid unless attested == true && %w[accepted not_sent indeterminate].include?(outcome) &&
      evidence_reference.is_a?(String) && evidence_reference.length <= 200

    reference = evidence_reference.strip.presence
    InvoiceDraftWorkflow.send(:with_seller, actor) do |user, shop|
      BillingIncident.require_enabled!
      BillingEmailLab.send(:require_lab!)
      BillingWorkflow.send(:require_locked_session!)
      raise Pundit::NotAuthorizedError unless shop.user_id == user.id && user.seller? && shop.closed_at.nil?

      incident = BillingIncident.lock.find(incident_id)
      raise Invalid unless %w[job_failed delivery_uncertain].include?(incident.kind) && incident.billing_email_delivery_id

      delivery = BillingEmailDelivery.lock.find(incident.billing_email_delivery_id)
      document = BillingDocument.lock.find(delivery.billing_document_id)
      raise Pundit::NotAuthorizedError unless BillingDocumentPolicy.new(user, document).retry_simulation?
      if document.kind == "credit"
        raise Invalid unless BillingEmailLab.credit_customer_id!(document:, shop:) == delivery.professional_customer_id
      end

      event = event_id.present? ? delivery.billing_email_delivery_events.find(event_id) : nil
      existing = BillingDeliveryReconciliation.find_by(request_key:)
      if existing
        raise Invalid unless existing.actor_id == user.id && existing.billing_incident_id == incident.id &&
          existing.outcome == outcome && existing.billing_email_delivery_event_id == event&.id &&
          existing.evidence_reference == reference

        next existing
      end
      raise Invalid unless incident.resolved_at.nil?

      event_types = delivery.billing_email_delivery_events.distinct.pluck(:event_type)
      conflicting_observation = BillingDeliveryObservation.where(billing_email_delivery: delivery)
        .where("source_key LIKE ? OR source_key LIKE ?", "provider_conflict:%", "provider_event:%").exists?
      raise Invalid if outcome != "indeterminate" && conflicting_observation

      case outcome
      when "accepted"
        raise Invalid unless event && %w[email.sent email.delivered email.opened].include?(event.event_type) &&
          (event_types & %w[email.failed email.bounced]).empty?
      when "not_sent"
        raise Invalid unless event.nil? && delivery.status == "blocked" && delivery.attempted_at.present? &&
          (delivery.last_error_code&.start_with?("revalidation:") ||
            delivery.last_error_code&.start_with?("channel:") &&
              BillingEmailChannelEvaluation.pretransport_blocked?(delivery)) && event_types.empty?
      when "indeterminate"
        raise Invalid if event
      end

      watermark = BillingDeliveryObservation.where(billing_email_delivery: delivery).maximum(:id) || 0
      decided_at = Time.current
      decision = BillingDeliveryReconciliation.create!(shop:, billing_incident: incident,
        billing_email_delivery: delivery, billing_email_delivery_event: event, actor: user,
        outcome:, evidence_reference: reference, observation_watermark: watermark, request_key:, decided_at:)
      unless outcome == "indeterminate"
        incident.update!(resolved_at: decided_at, resolved_by: user, resolution_reason: "delivery_reconciliation_#{outcome}")
      end
      decision
    end
  rescue BillingEmailLab::Invalid, ActiveRecord::RecordInvalid
    raise Invalid
  end
end
