class BillingUnattemptedProof
  def self.verify!(delivery:)
    BillingEmailLab.send(:require_lab!)
    BillingDeliveryBarrier.require_guards!
    raise BillingEmailLab::Invalid unless ActiveRecord::Base.connection.transaction_open? &&
      ActsAsTenant.current_tenant&.id == delivery.shop_id && delivery.eligibility_review_blocked_before_attempt?

    events = BillingDeliveryBarrierEvent.where(billing_email_delivery: delivery).order(:id).pluck(:event_type)
    raise BillingEmailLab::Invalid unless events == %w[created blocked_before_attempt]
    raise BillingEmailLab::Invalid if BillingDeliveryObservation.exists?(billing_email_delivery: delivery) ||
      BillingIncident.where(billing_email_delivery: delivery, kind: %w[job_failed delivery_uncertain]).exists? ||
      BillingEmailChannelEvaluation.exists?(billing_email_delivery: delivery, stage: "pre_transport")

    authorization = BillingExecutionAuthorization.find_by(billing_email_delivery: delivery,
      billing_document_id: delivery.billing_document_id)
    raise BillingEmailLab::Invalid unless authorization && authorization.predecessor_delivery_id.nil? &&
      BillingLocalSimulation.exists?(billing_email_delivery: delivery, billing_execution_authorization: authorization,
        billing_document_id: delivery.billing_document_id) &&
      BillingEmailChannelEvaluation.exists?(billing_email_delivery: delivery, stage: "request", decision: "allowed")
  rescue BillingDeliveryBarrier::Invalid => error
    raise BillingEmailLab::Invalid, "Billing delivery barrier verification failed", cause: error
  end
end
