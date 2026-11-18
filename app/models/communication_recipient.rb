class CommunicationRecipient < ApplicationRecord
  belongs_to :communication
  belongs_to :user
  has_many :communication_recipient_groups, dependent: :restrict_with_error
  has_many :groups, through: :communication_recipient_groups

  STATUSES = %w[pending sent failed suppressed unknown].freeze
  CHANNELS = %w[app email].freeze

  validates :channel, inclusion: { in: CHANNELS }
  validates :status, inclusion: { in: STATUSES }
  validates :confirmed_revision, numericality: { only_integer: true, greater_than: 0 }
  validates :confirmed_preference_revision, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :attempts, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validate :identity_matches_confirmation
  before_update :limit_delivery_changes
  before_destroy :prevent_changes

  def pending?
    status == "pending"
  end

  private
    def identity_matches_confirmation
      errors.add(:communication, :invalid) unless communication&.confirmed? &&
        confirmed_revision == communication.confirmed_revision
      errors.add(:suppression_reason, :invalid) if (status == "suppressed") != suppression_reason.present?
      errors.add(:delivered_at, :invalid) if (status == "sent") != delivered_at.present?
    end

    def limit_delivery_changes
      allowed = %w[status suppression_reason attempts last_error_code delivered_at updated_at]
      return if (changes_to_save.keys - allowed).empty?

      prevent_changes
    end

    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end
