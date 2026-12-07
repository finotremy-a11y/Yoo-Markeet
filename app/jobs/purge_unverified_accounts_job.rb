class PurgeUnverifiedAccountsJob < ApplicationJob
  queue_as :default

  # Retained sources hold account eligibility; they are not assigned a new retention period.
  RETAINED_REFERENCES = [
    %w[UserPhoneContact user_id],
    %w[NotificationPreference user_id],
    %w[NotificationPreferenceEvent user_id],
    %w[ConversationParticipant user_id],
    %w[Conversation created_by_id],
    %w[Message author_id],
    %w[MessageNotification recipient_id],
    %w[Communication author_id],
    %w[CommunicationTarget user_id],
    %w[CommunicationRecipient user_id],
    %w[MessageReport reported_by_id],
    %w[CommunicationModerationEvent actor_id],
    %w[CommunicationModerationEvent subject_user_id],
    %w[ModerationReviewRequest requested_by_id],
    %w[ModerationNotice recipient_id],
    %w[RetentionHold placed_by_id]
  ].map(&:freeze).freeze

  def perform(at: Time.current)
    candidates = User.where(email_verified_at: nil, moderation_suspended_at: nil, moderation_decision_id: nil)
      .where(unverified_account_expires_at: ..at)
    retained_references.each do |model_name, column|
      candidates = candidates.where.not(id: model_name.constantize.where.not(column => nil).select(column))
    end
    candidates.find_each do |user|
      user.with_lock do
        next if retained_reference?(user.id)

        if user.email_verified_at.nil? && !user.moderation_suspended? && user.moderation_decision_id.nil? &&
            user.unverified_account_expires_at && user.unverified_account_expires_at <= at
          PrivateDiscoveryCleanup.call(user: user)
          user.destroy!
        end
      end
    end
  end

  private
    def retained_reference?(user_id)
      retained_references.any? { |model_name, column| model_name.constantize.exists?(column => user_id) }
    end

    def retained_references
      return RETAINED_REFERENCES unless AccountMailDelivery.table_exists?

      RETAINED_REFERENCES + [ %w[AccountMailDelivery user_id] ]
    end
end
