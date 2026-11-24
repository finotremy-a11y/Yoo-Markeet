# Temporary, nominative, single-use collaborator invitation (MATRICE_CONSERVATION.md, line 14):
# usable 7 days, deleted by RetentionPurge 30 days after expiry. Only the SHA-256 digest of the token is
# stored; the journal refers to it through invitation_reference, which is unrelated to the token.
# == Schema Information
#
# Table name: shop_staff_invitations
#
#  id                   :bigint           not null, primary key
#  accepted_at          :datetime
#  expires_at           :datetime         not null
#  invitation_reference :uuid             not null
#  permissions          :string           default([]), not null, is an Array
#  recipient_email      :string           not null
#  revoked_at           :datetime
#  token_digest         :string           not null
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  invited_by_id        :bigint           not null
#  shop_id              :bigint           not null
#
# Indexes
#
#  index_shop_staff_invitations_on_expires_at              (expires_at)
#  index_shop_staff_invitations_on_id_and_shop_id          (id,shop_id) UNIQUE
#  index_shop_staff_invitations_on_invitation_reference    (invitation_reference) UNIQUE
#  index_shop_staff_invitations_on_invited_by_id           (invited_by_id)
#  index_shop_staff_invitations_on_shop_id_and_created_at  (shop_id,created_at)
#  index_shop_staff_invitations_on_shop_recipient_expiry   (shop_id,recipient_email,expires_at)
#  index_shop_staff_invitations_on_token_digest            (token_digest) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (invited_by_id => users.id)
#  fk_rails_...  (shop_id => shops.id)
#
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
