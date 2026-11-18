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
