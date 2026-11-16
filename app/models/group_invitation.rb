# == Schema Information
#
# Table name: group_invitations
#
#  id               :bigint           not null, primary key
#  accepted_at      :datetime
#  expires_at       :datetime         not null
#  recipient_email  :string           not null
#  revoked_at       :datetime
#  role             :string           not null
#  token_digest     :string           not null
#  created_at       :datetime         not null
#  updated_at       :datetime         not null
#  group_consent_id :bigint
#  group_id         :bigint           not null
#  invited_by_id    :bigint           not null
#  shop_id          :bigint           not null
#
# Indexes
#
#  idx_on_group_id_recipient_email_created_at_5b8411b3dc   (group_id,recipient_email,created_at)
#  index_group_invitations_on_group_consent_id             (group_consent_id)
#  index_group_invitations_on_group_id_and_shop_id         (group_id,shop_id)
#  index_group_invitations_on_group_recipient_role_expiry  (group_id,recipient_email,role,expires_at)
#  index_group_invitations_on_id_and_shop_id               (id,shop_id) UNIQUE
#  index_group_invitations_on_invited_by_id                (invited_by_id)
#  index_group_invitations_on_sender_role_time             (invited_by_id,role,created_at)
#  index_group_invitations_on_shop_id_and_created_at       (shop_id,created_at)
#  index_group_invitations_on_token_digest                 (token_digest) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  ([group_consent_id, shop_id] => group_consents[id, shop_id])
#  fk_rails_...  ([group_id, shop_id] => groups[id, shop_id])
#  fk_rails_...  (invited_by_id => users.id)
#  fk_rails_...  (shop_id => shops.id)
#
class GroupInvitation < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :group
  belongs_to :invited_by, class_name: "User"
  belongs_to :group_consent, optional: true

  normalizes :recipient_email, with: ->(email) { email&.strip&.downcase }

  validates :recipient_email, presence: true, length: { maximum: 254 },
    format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :role, inclusion: { in: %w[member primary deputy] }
  validates :token_digest, presence: true, uniqueness: true
  validates :expires_at, presence: true
  validate :identities_match
  validate :terminal_states_are_exclusive
  before_update :only_allow_terminal_transition

  scope :pending, -> { where(accepted_at: nil, revoked_at: nil) }

  def usable?(at: Time.current)
    accepted_at.nil? && revoked_at.nil? && expires_at > at && group.status.in?(%w[forming active])
  end

  private
    def identities_match
      errors.add(:group, :invalid) unless group && group.shop_id == shop_id
      errors.add(:group_consent, :invalid) if group_consent && group_consent.shop_id != shop_id
    end

    def terminal_states_are_exclusive
      errors.add(:base, :invalid) if accepted_at.present? && revoked_at.present?
    end

    def only_allow_terminal_transition
      allowed = %w[accepted_at revoked_at updated_at]
      valid_transition = (accepted_at_in_database.nil? && accepted_at.present? && revoked_at.nil?) ||
        (revoked_at_in_database.nil? && revoked_at.present? && accepted_at.nil?)
      return if valid_transition && (changes_to_save.keys - allowed).empty?

      errors.add(:base, :invalid)
      throw :abort
    end
end
