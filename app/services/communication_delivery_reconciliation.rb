class CommunicationDeliveryReconciliation
  class InvalidAction < StandardError; end

  def self.call(actor:, recipient:, action:, reason:, access_reason:)
    action = action.to_s
    reason = reason.to_s.strip
    access_reason = access_reason.to_s.strip
    raise InvalidAction unless CommunicationDeliveryReconciliationEvent::ACTIONS.include?(action) &&
      reason.present? && reason.length <= 500 && access_reason.present? && access_reason.length <= 500

    event = CommunicationDeliveryReconciliationEvent.transaction do
      RetentionHold.authorize!(actor, lock: true)
      recipient.with_lock do
        communication = Communication.lock.find_by(id: recipient.communication_id)
        raise InvalidAction unless recipient.status == "unknown" && recipient.channel == "email" &&
          communication&.confirmed? &&
          (action == "confirm_delivered" || recipient.attempts < 5)

        resulting_status = action == "confirm_delivered" ? "sent" : "pending"
        recipient.update!(status: resulting_status, delivered_at: resulting_status == "sent" ? Time.current : nil,
          last_error_code: action == "replay_confirmed_not_delivered" ? "OperatorConfirmedNonDelivery" : nil)
        PlatformAdminAccessLog.record_access!(actor:, subject: recipient, reason: access_reason)
        CommunicationDeliveryReconciliationEvent.create!(
          communication_recipient: recipient, actor:, shop_id: recipient.shop_id, action:,
          previous_status: "unknown", resulting_status:, reason:
        )
      end
    end

    if action == "replay_confirmed_not_delivered"
      CommunicationDeliveryJob.perform_later(recipient.id)
    end
    event
  rescue SecurityError
    raise Pundit::NotAuthorizedError
  end
end
