class BillingEligibilityReviewSubmission
  class Invalid < StandardError; end

  def self.submit!(actor:, incident_id:, request_key:, declaration:, recipient_digest:)
    BillingIncident.require_enabled!
    BillingEmailLab.send(:require_lab!)
    BillingWorkflow.send(:validate_key!, request_key)
    raise Invalid unless declaration.is_a?(Hash)

    declaration = declaration.deep_stringify_keys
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

      contact = BillingRetryEligibility.contact!(delivery:, user:, shop:)
      raise Invalid unless recipient_digest.is_a?(String) &&
        recipient_digest == Digest::SHA256.hexdigest(contact.email_address)
      existing = BillingEligibilityReview.find_by(request_key:)
      if existing
        raise Invalid unless existing.actor_id == user.id && existing.billing_incident_id == incident.id &&
          existing.declaration == declaration && existing.recipient_digest == recipient_digest

        next existing
      end

      BillingRetryEligibility.reviewable!(delivery:, incident:)
      BillingEmailLab.send(:validate_eligibility!, declaration)
      BillingEmailLab.send(:validate_dates!, declaration, document:)
      BillingEligibilityReview.create!(shop:, billing_incident: incident, actor: user, request_key:, declaration:,
        recipient_digest:)
    end
  rescue BillingEmailLab::Invalid, ActiveRecord::RecordInvalid
    raise Invalid
  end
end
