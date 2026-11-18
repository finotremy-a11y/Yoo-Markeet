# == Schema Information
#
# Table name: conversation_participants
#
#  id              :bigint           not null, primary key
#  joined_at       :datetime         not null
#  revoked_at      :datetime
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  conversation_id :bigint           not null
#  user_id         :bigint           not null
#
# Indexes
#
#  conversation_participants_active_user                           (user_id,conversation_id) WHERE (revoked_at IS NULL)
#  index_conversation_participants_on_conversation_id              (conversation_id)
#  index_conversation_participants_on_conversation_id_and_user_id  (conversation_id,user_id) UNIQUE
#  index_conversation_participants_on_user_id                      (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (conversation_id => conversations.id)
#  fk_rails_...  (user_id => users.id)
#
class ConversationParticipant < ApplicationRecord
  belongs_to :conversation
  belongs_to :user

  validates :joined_at, presence: true
  validates :user_id, uniqueness: { scope: :conversation_id }
end
