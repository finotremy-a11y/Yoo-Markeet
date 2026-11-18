class ConversationParticipant < ApplicationRecord
  belongs_to :conversation
  belongs_to :user

  validates :joined_at, presence: true
  validates :user_id, uniqueness: { scope: :conversation_id }
end
