# == Schema Information
#
# Table name: notification_preference_events
#
#  id                         :bigint           not null, primary key
#  consent_text_version       :string           not null
#  enabled                    :boolean          not null
#  occurred_at                :datetime         not null
#  origin                     :string           not null
#  previous_enabled           :boolean
#  revision                   :integer          not null
#  created_at                 :datetime         not null
#  updated_at                 :datetime         not null
#  actor_id                   :bigint           not null
#  notification_preference_id :bigint           not null
#  session_id                 :bigint           not null
#  user_id                    :bigint           not null
#
# Indexes
#
#  index_notification_preference_events_on_preference           (notification_preference_id)
#  index_notification_preference_events_on_preference_revision  (notification_preference_id,revision) UNIQUE
#  index_notification_preference_events_on_user_and_time        (user_id,occurred_at,id)
#  index_notification_preference_events_on_user_id              (user_id)
#
# Foreign Keys
#
#  fk_rails_...  ([notification_preference_id, user_id] => notification_preferences[id, user_id])
#  fk_rails_...  (actor_id => users.id)
#  fk_rails_...  (notification_preference_id => notification_preferences.id)
#  fk_rails_...  (user_id => users.id)
#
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
