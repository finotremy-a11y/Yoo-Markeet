# == Schema Information
#
# Table name: moderation_review_requests
#
#  id                                :bigint           not null, primary key
#  closed_at                         :datetime
#  created_at                        :datetime         not null
#  updated_at                        :datetime         not null
#  communication_moderation_event_id :bigint           not null
#  conversation_id                   :bigint           not null
#  requested_by_id                   :bigint           not null
#
# Indexes
#
#  index_moderation_review_requests_on_conversation_id  (conversation_id)
#  index_moderation_review_requests_on_requested_by_id  (requested_by_id)
#  moderation_reviews_conversation                      (conversation_id) UNIQUE
#  moderation_reviews_event                             (communication_moderation_event_id)
#  moderation_reviews_event_requester                   (communication_moderation_event_id,requested_by_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (communication_moderation_event_id => communication_moderation_events.id)
#  fk_rails_...  (conversation_id => conversations.id)
#  fk_rails_...  (requested_by_id => users.id)
#
class ModerationReviewRequest < ApplicationRecord
  belongs_to :communication_moderation_event
  belongs_to :requested_by, class_name: "User"
  belongs_to :conversation

  validate :private_support_participants
  before_update :prevent_context_changes

  private
    def private_support_participants
      return if conversation&.scope_kind == "support" && conversation.shop_id.nil? &&
        communication_moderation_event&.reviewable_by?(requested_by)

      errors.add(:base, :invalid)
    end

    def prevent_context_changes
      return if (changes_to_save.keys - %w[closed_at updated_at]).empty?

      errors.add(:base, :invalid)
      throw :abort
    end
end
