# == Schema Information
#
# Table name: communication_moderation_events
#
#  id                     :bigint           not null, primary key
#  action                 :string           not null
#  anonymized_at          :datetime
#  changeset              :jsonb            not null
#  closed_at              :datetime
#  occurred_at            :datetime         not null
#  reason                 :string(500)      not null
#  created_at             :datetime         not null
#  updated_at             :datetime         not null
#  actor_id               :bigint
#  group_id               :bigint
#  message_id             :bigint
#  message_report_id      :bigint
#  review_conversation_id :bigint
#  subject_user_id        :bigint
#
# Indexes
#
#  communication_moderation_events_retention                   (closed_at,anonymized_at)
#  communication_moderation_events_review                      (review_conversation_id) UNIQUE WHERE (review_conversation_id IS NOT NULL)
#  idx_on_review_conversation_id_cb50974866                    (review_conversation_id)
#  index_communication_moderation_events_on_actor_id           (actor_id)
#  index_communication_moderation_events_on_group_id           (group_id)
#  index_communication_moderation_events_on_message_id         (message_id)
#  index_communication_moderation_events_on_message_report_id  (message_report_id)
#  index_communication_moderation_events_on_subject_user_id    (subject_user_id)
#
# Foreign Keys
#
#  fk_rails_...  (actor_id => users.id)
#  fk_rails_...  (group_id => groups.id)
#  fk_rails_...  (message_id => messages.id)
#  fk_rails_...  (message_report_id => message_reports.id)
#  fk_rails_...  (review_conversation_id => conversations.id) ON DELETE => nullify
#  fk_rails_...  (subject_user_id => users.id)
#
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
