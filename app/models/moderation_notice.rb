class ModerationNotice < ApplicationRecord
  belongs_to :communication_moderation_event
  belongs_to :recipient, class_name: "User"
  validates :status, inclusion: { in: %w[pending sending sent failed suppressed unknown] }
  after_create_commit :enqueue_email

  private
    def enqueue_email
      ModerationNoticeEmailJob.perform_later(id)
    end
end
