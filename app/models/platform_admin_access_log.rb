# == Schema Information
#
# Table name: platform_admin_access_logs
#
#  id           :bigint           not null, primary key
#  reason       :string           not null
#  subject_type :string           not null
#  created_at   :datetime         not null
#  actor_id     :bigint           not null
#  subject_id   :string           not null
#
# Indexes
#
#  index_platform_admin_access_logs_on_actor_id  (actor_id)
#  index_platform_admin_access_logs_on_subject   (subject_type,subject_id,created_at)
#
# Foreign Keys
#
#  fk_rails_...  (actor_id => users.id)
#
class PlatformAdminAccessLog < ApplicationRecord
  belongs_to :actor, class_name: "User"

  validates :subject_type, :subject_id, :reason, presence: true
  validates :reason, length: { maximum: 500 }

  def self.record_access!(actor:, subject:, reason:)
    unless actor.platform_admin? && Current.session&.user_id == actor.id && Current.session.mfa_verified_at.present?
      raise SecurityError, "A verified platform administrator session is required"
    end

    create!(
      actor:,
      subject_type: subject.class.name,
      subject_id: subject.id.to_s,
      reason: reason.to_s.strip
    )
  end
end
