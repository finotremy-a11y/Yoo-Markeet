class PlatformExportAttempt < ApplicationRecord
  acts_as_tenant :shop

  STATUSES = %w[reserved completed failed uncertain resolved].freeze
  RESOLUTION_OUTCOMES = %w[not_restituted server_completed indeterminate].freeze

  belongs_to :shop
  belongs_to :platform_export_authorization, inverse_of: :attempts
  belongs_to :resolved_by, class_name: "User", optional: true
  has_many :events, class_name: "PlatformExportAuthorizationEvent", inverse_of: :platform_export_attempt

  validates :attempt_key, :status, :reserved_at, presence: true
  validates :status, inclusion: { in: STATUSES }
  validates :content_digest, format: { with: /\A[0-9a-f]{64}\z/ }, allow_nil: true
  validates :resolution_outcome, inclusion: { in: RESOLUTION_OUTCOMES }, allow_nil: true
  validate :resolution_is_documented
  validate :resolver_is_present, on: :create

  private
    def resolution_is_documented
      resolved = status == "resolved"
      details_present = resolved_at.present? && reviewed_at.present? &&
        resolution_outcome.present? && resolution_reason.present?
      details_absent = resolved_at.nil? && reviewed_at.nil? &&
        resolution_outcome.nil? && resolution_reason.nil?
      valid = if resolved
        finished_at.present? && details_present
      elsif status == "reserved"
        finished_at.nil? && details_absent
      else
        finished_at.present? && details_absent
      end
      return if valid

      errors.add(:base, :invalid)
    end

    def resolver_is_present
      errors.add(:resolved_by, :blank) if status == "resolved" && resolved_by_id.blank?
    end
end
