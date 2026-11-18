class CommunicationDeliveryReconciliation
  class InvalidAction < StandardError; end

  def self.call(actor:, recipient:, action:, reason:, access_reason:, non_delivery_confirmed: false, expected_attempt: nil)
    action = action.to_s
    reason = reason.to_s.strip
    access_reason = access_reason.to_s.strip
    raise InvalidAction unless CommunicationDeliveryReconciliationEvent::ACTIONS.include?(action) &&
      reason.present? && reason.length <= 500 && access_reason.present? && access_reason.length <= 500
    raise InvalidAction if action == "replay_confirmed_not_delivered" && non_delivery_confirmed != true

    event = CommunicationDeliveryReconciliationEvent.transaction do
      RetentionHold.authorize!(actor, lock: true)
      communication = Communication.lock.find_by(id: recipient.communication_id)
      recipient.with_lock do
        raise InvalidAction unless recipient.status == "unknown" && recipient.channel == "email" &&
          communication&.confirmed? &&
          (expected_attempt.nil? || expected_attempt.to_s == recipient.attempts.to_s) &&
          (action == "confirm_delivered" || recipient.attempts < NotificationEmailAttempt::LIMIT)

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
      ActiveRecord.after_all_transactions_commit { CommunicationDeliveryJob.perform_later(recipient.id) }
    end
    event
  rescue SecurityError
    raise Pundit::NotAuthorizedError
  end

  def self.reconcile_notification(actor:, source:, record:, expected_attempt:, action:, reason:, access_reason:,
    non_delivery_confirmed: false)
    reason = reason.to_s.strip
    access_reason = access_reason.to_s.strip
    raise InvalidAction unless CommunicationDeliveryReconciliationEvent::ACTIONS.include?(action) &&
      reason.present? && reason.length <= 500 && access_reason.present? && access_reason.length <= 500
    replay = action == "replay_confirmed_not_delivered"
    raise InvalidAction if replay && non_delivery_confirmed != true

    event = NotificationEmailReconciliationEvent.transaction do
      RetentionHold.authorize!(actor, lock: true)
      record.with_lock do
        attempt = source.attempts(record)
        raise InvalidAction unless source.uncertain.exists?(id: record.id) && expected_attempt.to_s == attempt.to_s &&
          (!replay || attempt < NotificationEmailAttempt::LIMIT)

        status = replay ? "pending" : "sent"
        source.transition!(record, status)
        PlatformAdminAccessLog.record_access!(actor:, subject: record, reason: access_reason)
        NotificationEmailReconciliationEvent.create!(
          **source.audit_attributes(record), actor:, attempt:, action:, reason:,
          previous_status: "unknown", resulting_status: status
        )
      end
    end
    ActiveRecord.after_all_transactions_commit { source.enqueue(record) } if replay
    event
  rescue SecurityError
    raise Pundit::NotAuthorizedError
  end
end
