class ModerationNoticeDispatchJob < ApplicationJob
  queue_as :default

  def perform
    NotificationEmailAttempt.recover(ModerationNotice.all, started: :attempted_at)
    ModerationNotice.where(status: "pending", attempts: ...NotificationEmailAttempt::LIMIT).find_each do |notice|
      ModerationNoticeEmailJob.perform_later(notice.id)
    end
  end
end
