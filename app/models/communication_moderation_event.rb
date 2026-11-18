class CommunicationModerationEvent < ApplicationRecord
  ACTIONS = %w[hide_message suspend_account reactivate_account suspend_group reactivate_group dismiss_report resolve_report uphold_review grant_review].freeze

  belongs_to :actor, class_name: "User", optional: true
  belongs_to :subject_user, class_name: "User", optional: true
  belongs_to :group, optional: true
  belongs_to :message, optional: true
  belongs_to :message_report, optional: true
  belongs_to :review_conversation, class_name: "Conversation", optional: true

  validates :action, inclusion: { in: ACTIONS }
  validates :reason, presence: true, length: { maximum: 500 }
  validates :occurred_at, presence: true
  before_update :prevent_decision_changes
  before_destroy { throw :abort }

  def shop
    ActsAsTenant.without_tenant do
      group_id ? group.shop : (message_id ? message.conversation.shop : message_report&.shop)
    end
  end

  def shop_id
    shop&.id
  end

  def affected_user_ids
    return [ subject_user_id ] if subject_user_id
    return [ message.author_id ] if message_id
    return [ message_report.reported_by_id ] if message_report_id
    return [] unless group_id

    ActsAsTenant.with_tenant(shop) do
      [ shop.user_id, *group.group_memberships.active.where(role: %w[primary deputy]).pluck(:user_id) ].uniq
    end
  end

  def reviewable_by?(user)
    anonymized_at.nil? && affected_user_ids.include?(user&.id)
  end

  private
    def prevent_decision_changes
      return if (changes_to_save.keys - %w[review_conversation_id closed_at updated_at]).empty?

      errors.add(:base, :invalid)
      throw :abort
    end
end
