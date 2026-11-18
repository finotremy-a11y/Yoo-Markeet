class ModerationNoticeEmailJob < ApplicationJob
  queue_as :default

  def perform(notice_id)
    ActsAsTenant.without_tenant do
      reference = ModerationNotice.find_by(id: notice_id)
      return unless reference

      attempt = NotificationEmailAttempt.claim(reference, started: :attempted_at)
      return unless attempt

      ModerationNotice.transaction do
        recipient = User.lock("FOR NO KEY UPDATE").find(reference.recipient_id)
        notice = ModerationNotice.lock.find_by(id: notice_id)
        return unless NotificationEmailAttempt.current?(notice, attempt)

        unless recipient.personal_history_access? && notice.communication_moderation_event.anonymized_at.nil?
          notice.update!(status: "suppressed")
          return
        end
        if recipient.alert_email_addresses.empty?
          notice.update!(status: "failed", last_error_code: "NoVerifiedAddress")
          return
        end
        NotificationEmailAttempt.deliver(notice, sent: { sent_at: Time.current }) do
          ModerationNoticeMailer.decision(notice).deliver_now
        end
      end
    end
  end
end
