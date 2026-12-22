class BillingRetryEligibility
  def self.reviewable!(delivery:, incident:)
    raise BillingEmailLab::Invalid unless incident.kind == "eligibility_expired" &&
      incident.billing_email_delivery_id == delivery.id && incident.resolved_at.nil?

    if delivery.status == "pending" && delivery.attempted_at.nil? || delivery.eligibility_review_blocked_before_attempt?
      if delivery.status == "blocked"
        raise BillingEmailLab::Invalid if BillingIncident.where(billing_email_delivery_id: delivery.id,
          kind: %w[job_failed delivery_uncertain]).exists?
      end
      today = Time.current.in_time_zone("Paris").to_date
      raise BillingEmailLab::Invalid unless BillingIncidentMonitor.send(:review_date!, delivery) <= today
    else
      BillingExecutionWorkflow.reconciliations_for!([ delivery ])
    end
  end

  def self.contact!(delivery:, user:, shop:)
    document = BillingDocument.lock.find(delivery.billing_document_id)
    if document.kind == "credit"
      raise BillingEmailLab::Invalid unless BillingEmailLab.credit_customer_id!(document:, shop:) == delivery.professional_customer_id
    end
    InvoiceDraftAccessLock.lock_customer!(shop_id: shop.id, customer_id: delivery.professional_customer_id, user_id: user.id)
    contact = ProfessionalContact.lock.find_by!(id: delivery.professional_contact_id, shop_id: shop.id,
      professional_customer_id: delivery.professional_customer_id, archived_at: nil)
    raise BillingEmailLab::Invalid unless contact.functions.include?("billing") &&
      BillingEmailLab.send(:synthetic_address?, contact.email_address)

    contact
  end

  def self.start_cycle!(actor:, incident_id:)
    BillingIncident.require_enabled!
    BillingEmailLab.send(:require_lab!)
    InvoiceDraftWorkflow.send(:with_seller, actor) do |user, shop|
      BillingIncident.require_enabled!
      BillingEmailLab.send(:require_lab!)
      BillingWorkflow.send(:require_locked_session!)
      raise Pundit::NotAuthorizedError unless shop.user_id == user.id && user.seller? && shop.closed_at.nil?

      source = BillingIncident.lock.find(incident_id)
      raise BillingEmailLab::Invalid unless %w[job_failed delivery_uncertain].include?(source.kind) &&
        source.billing_email_delivery_id.present?

      delivery = BillingEmailDelivery.lock.find(source.billing_email_delivery_id)
      document = BillingDocument.lock.find(delivery.billing_document_id)
      raise Pundit::NotAuthorizedError unless BillingDocumentPolicy.new(user, document).retry_simulation?

      BillingExecutionWorkflow.reconciliations_for!([ delivery ])
      contact!(delivery:, user:, shop:)
      BillingIncident.record_delivery!(kind: "eligibility_expired", delivery:)
    end
  end
end
