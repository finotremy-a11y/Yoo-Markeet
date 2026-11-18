# Journal de sécurité distinct des comptes : il ne référence l'utilisateur que par un identifiant
# sans clé étrangère et ne contient ni adresse IP ni justificatif.
# == Schema Information
#
# Table name: security_events
#
#  id              :bigint           not null, primary key
#  event_type      :string           not null
#  occurred_at     :datetime         not null
#  recorded_by     :string           not null
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  subject_user_id :bigint
#
# Indexes
#
#  index_security_events_on_occurred_at                      (occurred_at)
#  index_security_events_on_subject_user_id_and_occurred_at  (subject_user_id,occurred_at)
#
class SecurityEvent < ApplicationRecord
  EVENT_TYPES = %w[platform_admin_manual_recovery].freeze

  validates :event_type, inclusion: { in: EVENT_TYPES }
  validates :recorded_by, presence: true, length: { maximum: 100 }
  validates :occurred_at, presence: true
  after_create :record_personal_notification

  private
    def record_personal_notification
      user = User.find_by(id: subject_user_id)
      PersonalNotification.record!(user:, kind: "security", source_key: "security_event:#{id}") if user
    end
end
