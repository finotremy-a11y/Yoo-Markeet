class CommunicationModerationRetention
  def self.reports(cutoff)
    purged = held = 0
    MessageReport.where(closed_at: ..cutoff).find_each do |reference|
      MessageReport.transaction do
        report = MessageReport.lock.find_by(id: reference.id)
        next unless report&.closed_at && report.closed_at <= cutoff

        events = CommunicationModerationEvent.where(message_report_id: report.id)
        if held?(report) || events.any? { |event| held?(event) || ModerationReviewRequest.exists?(communication_moderation_event: event, closed_at: nil) }
          held += 1
          next
        end
        events.update_all(message_report_id: nil, subject_user_id: report.reported_by_id)
        RetentionHold.where(record_type: "MessageReport", record_id: report.id).delete_all
        report.destroy!
        purged += 1
      end
    end
    [ purged, held ]
  end

  def self.reviews(cutoff)
    purged = held = 0
    ModerationReviewRequest.where(closed_at: ..cutoff).find_each do |reference|
      ModerationReviewRequest.transaction do
        review = ModerationReviewRequest.lock.find_by(id: reference.id)
        next unless review&.closed_at && review.closed_at <= cutoff

        event = review.communication_moderation_event
        conversation = review.conversation
        if [ review, event, conversation ].any? { |record| held?(record) }
          held += 1
          next
        end
        RetentionHold.where(record_type: "ModerationReviewRequest", record_id: review.id).delete_all
        review.destroy!
        conversation.destroy! unless conversation.messages.exists?
        purged += 1
      end
    end
    [ purged, held ]
  end

  def self.decisions(cutoff)
    purged = held = 0
    CommunicationModerationEvent.where(closed_at: ..cutoff, anonymized_at: nil).find_each do |reference|
      CommunicationModerationEvent.transaction do
        event = CommunicationModerationEvent.lock.find_by(id: reference.id)
        next unless event&.closed_at && event.closed_at <= cutoff && !event.anonymized_at

        if held?(event) || ModerationReviewRequest.exists?(communication_moderation_event: event)
          held += 1
          next
        end
        User.where(moderation_decision_id: event.id).update_all(moderation_decision_id: nil)
        PersonalNotification.where(moderation_event_id: event.id).destroy_all
        ModerationNotice.where(communication_moderation_event: event).delete_all
        CommunicationModerationEvent.where(id: event.id).update_all(actor_id: nil, subject_user_id: nil,
          group_id: nil, message_id: nil, message_report_id: nil, review_conversation_id: nil,
          reason: RetentionHold::REDACTED_REASON, changeset: {}, anonymized_at: Time.current)
        RetentionHold.where(record_type: "CommunicationModerationEvent", record_id: event.id).delete_all
        purged += 1
      end
    end
    [ purged, held ]
  end

  def self.held?(record)
    RetentionHold.active.exists?(record_type: record.class.name, record_id: record.id)
  end
end
