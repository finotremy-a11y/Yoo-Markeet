class ModerationNoticeEmailJob < ApplicationJob
  queue_as :default

  def perform(notice_id)
    ActsAsTenant.without_tenant do
      reference = ModerationNotice.find_by(id: notice_id)
      return unless reference

      ModerationNotice.transaction do
        recipient = User.lock("FOR NO KEY UPDATE").find(reference.recipient_id)
        notice = ModerationNotice.lock.find_by(id: notice_id)
        return unless notice&.status == "pending"

        unless recipient.personal_history_access? && notice.communication_moderation_event.anonymized_at.nil?
          notice.update!(status: "suppressed")
          return
        end
        if recipient.alert_email_addresses.empty?
          notice.update!(status: "failed", last_error_code: "NoVerifiedAddress")
          return
        end
        notice.update!(status: "sending", attempts: notice.attempts + 1, attempted_at: Time.current)
      end

      notice = ModerationNotice.find(notice_id)
      begin
        ModerationNoticeMailer.decision(notice).deliver_now
        notice.with_lock { notice.update!(status: "sent", sent_at: Time.current, last_error_code: nil) }
      rescue StandardError => error
        notice.with_lock { notice.update!(status: "unknown", last_error_code: error.class.name.first(120)) }
        Rails.logger.error("Moderation notice delivery uncertain notice_id=#{notice.id}")
      end
    end
  end
end
