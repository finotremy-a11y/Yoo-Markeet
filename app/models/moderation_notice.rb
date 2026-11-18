# == Schema Information
#
# Table name: moderation_notices
#
#  id                                :bigint           not null, primary key
#  attempted_at                      :datetime
#  attempts                          :integer          default(0), not null
#  last_error_code                   :string
#  sent_at                           :datetime
#  status                            :string           default("pending"), not null
#  created_at                        :datetime         not null
#  updated_at                        :datetime         not null
#  communication_moderation_event_id :bigint           not null
#  recipient_id                      :bigint           not null
#
# Indexes
#
#  index_moderation_notices_on_recipient_id   (recipient_id)
#  index_moderation_notices_on_status_and_id  (status,id)
#  moderation_notices_event                   (communication_moderation_event_id)
#  moderation_notices_source_recipient        (communication_moderation_event_id,recipient_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (communication_moderation_event_id => communication_moderation_events.id)
#  fk_rails_...  (recipient_id => users.id)
#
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
