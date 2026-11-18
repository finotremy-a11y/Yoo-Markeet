class ModerationNoticeDispatchJob < ApplicationJob
  queue_as :default

  def perform
    ModerationNotice.where(status: "sending").where(attempted_at: ..10.minutes.ago)
      .update_all(status: "unknown", last_error_code: "InterruptedDelivery")
    ModerationNotice.where(status: "pending").find_each do |notice|
      ModerationNoticeEmailJob.perform_later(notice.id)
    end
  end
end
