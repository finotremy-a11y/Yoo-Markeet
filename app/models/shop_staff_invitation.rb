# Temporary, nominative, single-use collaborator invitation (MATRICE_CONSERVATION.md, line 14):
# usable 7 days, deleted by RetentionPurge 30 days after expiry. Only the SHA-256 digest of the token is
# stored; the journal refers to it through invitation_reference, which is unrelated to the token.
class ShopStaffInvitation < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :invited_by, class_name: "User"

  normalizes :recipient_email, with: ->(email) { email&.strip&.downcase }

  validates :recipient_email, presence: true, length: { maximum: 254 }, format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :token_digest, presence: true, uniqueness: true
  validates :invitation_reference, presence: true, uniqueness: true
  validates :expires_at, presence: true
  validate :permissions_are_a_valid_set
  validate :terminal_states_are_exclusive
  before_update :only_allow_terminal_transition

  scope :pending, -> { where(accepted_at: nil, revoked_at: nil) }

  def self.digest(token)
    Digest::SHA256.hexdigest(token.to_s)
  end

  def pending?
    accepted_at.nil? && revoked_at.nil?
  end

  def usable?(at: Time.current)
    pending? && expires_at > at
  end

  private
    def permissions_are_a_valid_set
      return if permissions.is_a?(Array) && permissions.uniq.size == permissions.size && ShopStaffPermission.valid_set?(permissions)

      errors.add(:permissions, :invalid)
    end

    def terminal_states_are_exclusive
      errors.add(:base, :invalid) if accepted_at.present? && revoked_at.present?
    end

    def only_allow_terminal_transition
      valid_transition = (accepted_at_in_database.nil? && accepted_at.present? && revoked_at.nil?) ||
        (revoked_at_in_database.nil? && revoked_at.present? && accepted_at.nil?)
      return if valid_transition && (changes_to_save.keys - %w[accepted_at revoked_at updated_at]).empty?

      errors.add(:base, :invalid)
      throw :abort
    end
end
