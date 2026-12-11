class PlatformExportAuthorization < ApplicationRecord
  acts_as_tenant :shop

  STATUSES = %w[pending approved refused expired revoked consumed].freeze

  belongs_to :shop
  belongs_to :requested_by, class_name: "User", optional: true
  belongs_to :decided_by, class_name: "User", optional: true
  belongs_to :revoked_by, class_name: "User", optional: true
  belongs_to :previous_authorization, class_name: "PlatformExportAuthorization", optional: true
  has_many :items, class_name: "PlatformExportAuthorizationItem", inverse_of: :platform_export_authorization
  has_many :attempts, class_name: "PlatformExportAttempt", inverse_of: :platform_export_authorization
  has_many :events, class_name: "PlatformExportAuthorizationEvent", inverse_of: :platform_export_authorization

  validates :purpose, :recipient, :status, :scope_digest, :submitted_at, :pending_expires_at, presence: true
  validates :status, inclusion: { in: STATUSES }
  validates :scope_version, numericality: { only_integer: true, greater_than: 0 }
  validates :scope_digest, format: { with: /\A[0-9a-f]{64}\z/ }
  validate :pending_expiry_matches_submission
  validate :authorization_expiry_matches_decision
  validate :state_timestamps_are_consistent
  validate :action_actors_are_present, on: :create

  private
    def pending_expiry_matches_submission
      return if submitted_at.blank? || pending_expires_at == submitted_at + 168.hours

      errors.add(:pending_expires_at, :invalid)
    end

    def authorization_expiry_matches_decision
      return if authorization_expires_at.nil?
      return if decided_at.present? && authorization_expires_at == decided_at + 24.hours

      errors.add(:authorization_expires_at, :invalid)
    end

    def state_timestamps_are_consistent
      consistent = case status
      when "pending"
        decided_at.nil? && authorization_expires_at.nil? && revoked_at.nil? && consumed_at.nil? && closed_at.nil?
      when "approved"
        decided_at.present? && authorization_expires_at == decided_at + 24.hours &&
          revoked_at.nil? && consumed_at.nil? && closed_at.nil?
      when "refused"
        decided_at.present? && authorization_expires_at.nil? && revoked_at.nil? &&
          consumed_at.nil? && closed_at.present?
      when "expired"
        revoked_at.nil? && consumed_at.nil? && closed_at.present?
      when "revoked"
        decided_at.present? && authorization_expires_at == decided_at + 24.hours &&
          revoked_at.present? && revocation_reason.present? && consumed_at.nil? && closed_at.present?
      when "consumed"
        decided_at.present? && authorization_expires_at == decided_at + 24.hours &&
          consumed_at.present? && revoked_at.nil?
      else
        false
      end
      return if consistent

      errors.add(:base, :invalid)
    end

    def action_actors_are_present
      errors.add(:requested_by, :blank) if requested_by_id.blank?
      errors.add(:decided_by, :blank) if decided_at.present? && decided_by_id.blank?
      errors.add(:revoked_by, :blank) if revoked_at.present? && revoked_by_id.blank?
    end
end
