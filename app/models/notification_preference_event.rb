class NotificationPreferenceEvent < ApplicationRecord
  belongs_to :user
  belongs_to :actor, class_name: "User"
  belongs_to :notification_preference

  validates :enabled, inclusion: { in: [ true, false ] }
  validates :revision, numericality: { only_integer: true, greater_than: 0 }
  validates :origin, inclusion: { in: %w[user legacy_email] }
  validates :consent_text_version, :occurred_at, :session_id, presence: true
  validate :identities_match
  before_update :prevent_changes
  before_destroy :prevent_changes

  private
    def identities_match
      errors.add(:user, :invalid) unless notification_preference&.user_id == user_id && actor_id == user_id
    end

    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end
