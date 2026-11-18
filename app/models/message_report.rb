# == Schema Information
#
# Table name: message_reports
#
#  id             :bigint           not null, primary key
#  closed_at      :datetime
#  reason         :string(500)      not null
#  status         :string           default("open"), not null
#  created_at     :datetime         not null
#  updated_at     :datetime         not null
#  message_id     :bigint           not null
#  reported_by_id :bigint           not null
#
# Indexes
#
#  index_message_reports_on_message_id             (message_id)
#  index_message_reports_on_reported_by_id         (reported_by_id)
#  index_message_reports_on_status_and_created_at  (status,created_at)
#  message_reports_one_open_per_reporter           (message_id,reported_by_id) UNIQUE WHERE ((status)::text = 'open'::text)
#
# Foreign Keys
#
#  fk_rails_...  (message_id => messages.id)
#  fk_rails_...  (reported_by_id => users.id)
#
class MessageReport < ApplicationRecord
  belongs_to :message
  belongs_to :reported_by, class_name: "User"
  has_many :communication_moderation_events, dependent: :restrict_with_error

  validates :reason, presence: true, length: { maximum: 500 }
  validates :status, inclusion: { in: %w[open dismissed actioned] }
  before_update :prevent_context_changes

  def shop
    message.conversation.shop
  end

  def shop_id
    message.conversation.shop_id
  end

  private
    def prevent_context_changes
      return if (changes_to_save.keys & %w[message_id shop_id reported_by_id reason]).empty?

      errors.add(:base, :invalid)
      throw :abort
    end
end
