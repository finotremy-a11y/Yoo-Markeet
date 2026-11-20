class SmsDeliveryReconciliation
  class InvalidAction < StandardError; end

  def self.call(actor:, attempt:, action:, reason:, access_reason:, attestation:, evidence_reference:)
    action = action.to_s
    reason = reason.to_s.strip
    access_reason = access_reason.to_s.strip
    evidence_reference = evidence_reference.to_s.strip
    expected_attestation = {
      "confirm_delivered" => "provider_delivery_confirmed",
      "confirm_not_charged" => "provider_non_delivery_and_no_charge_confirmed"
    }[action]
    unless expected_attestation && attestation == expected_attestation &&
        reason.present? && reason.length <= 500 && access_reason.present? && access_reason.length <= 500 &&
        evidence_reference.present? && evidence_reference.length <= 200
      raise InvalidAction
    end

    SmsDeliveryReconciliationEvent.transaction do
      RetentionHold.authorize!(actor, lock: true)
      current = SmsAttempt.lock.find(attempt.id)
      unless current.operation == "delivery" &&
          current.status.in?(%w[claimed uncertain accepted queued sending sent undelivered failed canceled contradiction])
        raise InvalidAction
      end

      previous_status = current.status
      if action == "confirm_delivered"
        SmsBudgetLedger.commit!(current.sms_budget_reservation)
        current.update!(status: "reconciled", provider_status: "delivered",
          completed_at: Time.current)
      else
        SmsBudgetLedger.release!(current.sms_budget_reservation, attested: true)
        current.update!(status: "reconciled", completed_at: Time.current)
      end
      PlatformAdminAccessLog.record_access!(actor:, subject: current, reason: access_reason)
      SmsDeliveryReconciliationEvent.create!(
        sms_attempt: current, actor:, action:, previous_status:, resulting_status: "reconciled",
        reason:, attestation:, evidence_reference:
      )
    end
  rescue SecurityError
    raise Pundit::NotAuthorizedError
  end
end
