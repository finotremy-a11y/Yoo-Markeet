# == Schema Information
#
# Table name: users
#
#  id                                  :bigint           not null, primary key
#  account_closed_at                   :datetime
#  account_mail_password_reset_generation :bigint           default(0), not null
#  email_address                       :string           not null
#  email_change_token_digest           :string
#  email_change_token_expires_at       :datetime
#  email_verification_token_digest     :string
#  email_verification_token_expires_at :datetime
#  email_verified_at                   :datetime
#  moderation_suspended_at             :datetime
#  password_digest                     :string           not null
#  pending_email_address               :string
#  pending_secondary_email_address     :string
#  platform_admin                      :boolean          default(FALSE), not null
#  promotional_consent_at              :datetime
#  promotional_emails_enabled          :boolean          default(FALSE), not null
#  secondary_email_address             :string
#  secondary_email_token_digest        :string
#  secondary_email_token_expires_at    :datetime
#  secondary_email_verified_at         :datetime
#  seller                              :boolean          default(FALSE), not null
#  service_email_notifications         :boolean          default(TRUE), not null
#  unverified_account_expires_at       :datetime
#  webauthn_user_handle                :string
#  created_at                          :datetime         not null
#  updated_at                          :datetime         not null
#  moderation_decision_id              :bigint
#
# Indexes
#
#  index_users_on_email_address                    (email_address) UNIQUE
#  index_users_on_email_change_token_digest        (email_change_token_digest) UNIQUE WHERE (email_change_token_digest IS NOT NULL)
#  index_users_on_email_verification_token_digest  (email_verification_token_digest) UNIQUE WHERE (email_verification_token_digest IS NOT NULL)
#  index_users_on_moderation_decision_id           (moderation_decision_id)
#  index_users_on_pending_email_address            (pending_email_address) UNIQUE WHERE (pending_email_address IS NOT NULL)
#  index_users_on_platform_admin                   (platform_admin) UNIQUE WHERE (platform_admin = true)
#  index_users_on_secondary_email_token_digest     (secondary_email_token_digest) UNIQUE WHERE (secondary_email_token_digest IS NOT NULL)
#  index_users_on_seller                           (seller)
#  index_users_on_unverified_account_expires_at    (unverified_account_expires_at)
#  index_users_on_webauthn_user_handle             (webauthn_user_handle) UNIQUE WHERE (webauthn_user_handle IS NOT NULL)
#
# Foreign Keys
#
#  fk_rails_...  (moderation_decision_id => communication_moderation_events.id)
#
class User < ApplicationRecord
  # Actions réservées aux adresses vérifiées. Les futurs parcours (commande, administration de groupe,
  # invitations) doivent passer par may_perform? plutôt que de tester l'adresse eux-mêmes.
  VERIFICATION_REQUIRED_ACTIONS = %i[order apply_as_seller administer_group accept_invitation manage_staff].freeze

  has_secure_password reset_token: { expires_in: 24.hours }

  generates_token_for :account_mail_password_reset, expires_in: 24.hours do
    [ password_salt&.last(10), account_mail_password_reset_generation ]
  end

  has_many :sessions, dependent: :destroy
  has_many :account_email_deliveries, dependent: :delete_all
  has_many :webauthn_credentials, dependent: :destroy
  has_many :mfa_recovery_codes, dependent: :destroy
  has_many :sms_attempts, dependent: :restrict_with_exception
  has_many :sms_budget_reservations, dependent: :restrict_with_exception
  has_one :seller_application
  has_one :shop
  belongs_to :moderation_decision, class_name: "CommunicationModerationEvent", optional: true

  normalizes :email_address, :pending_email_address, :secondary_email_address, :pending_secondary_email_address, with: ->(email) { email&.strip&.downcase }

  before_validation :set_unverified_account_expiration, on: :create
  validates :email_address, presence: true, uniqueness: true, length: { maximum: 254 }, format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :pending_email_address, length: { maximum: 254 }, format: { with: URI::MailTo::EMAIL_REGEXP }, uniqueness: true, allow_blank: true
  validates :secondary_email_address, :pending_secondary_email_address, length: { maximum: 254 }, format: { with: URI::MailTo::EMAIL_REGEXP }, allow_blank: true
  validate :secondary_email_differs_from_primary
  validate :promotional_consent_is_consistent
  validate :promotional_consent_requires_verified_email
  validate :platform_admin_has_mfa, if: :platform_admin?

  def email_verified?
    email_verified_at.present?
  end

  def active?
    account_closed_at.nil? && !moderation_suspended?
  end

  def moderation_suspended?
    moderation_suspended_at.present?
  end

  def personal_history_access?
    account_closed_at.nil?
  end

  def moderation_review_conversation?(conversation)
    return false unless personal_history_access? && conversation&.scope_kind == "support"

    ModerationReviewRequest.exists?(conversation_id: conversation.id, requested_by_id: id)
  end

  def may_perform?(action)
    raise ArgumentError, "Unknown verification-gated action: #{action}" unless VERIFICATION_REQUIRED_ACTIONS.include?(action)

    active? && email_verified?
  end

  def account_display_name
    account_closed_at? ? I18n.t("accounts.closed_display_name") : email_address
  end

  def eligible_for_promotional_email?
    NotificationPreferences.enabled?(user: self, category: "promotions", channel: "email")
  end

  def alert_email_addresses
    return [] unless personal_history_access?

    [ (email_address if email_verified?), (secondary_email_address if secondary_email_verified_at.present?) ].compact.uniq
  end

  def platform_admin_mfa_configured?
    webauthn_credentials.exists?
  end

  def platform_admin_recovery_configured?
    mfa_recovery_codes.where(used_at: nil).exists?
  end

  private
    def set_unverified_account_expiration
      self.unverified_account_expires_at ||= 30.days.from_now if email_verified_at.nil?
    end

    def promotional_consent_is_consistent
      if promotional_emails_enabled? && promotional_consent_at.blank?
        errors.add(:promotional_consent_at, :blank)
      elsif !promotional_emails_enabled? && promotional_consent_at.present?
        errors.add(:promotional_consent_at, :invalid)
      end
    end

    def secondary_email_differs_from_primary
      errors.add(:secondary_email_address, :invalid) if secondary_email_address == email_address
      errors.add(:pending_secondary_email_address, :invalid) if pending_secondary_email_address == email_address
    end

    def promotional_consent_requires_verified_email
      if promotional_emails_enabled? && !email_verified?
        errors.add(:promotional_emails_enabled, :invalid)
      end
    end

    def platform_admin_has_mfa
      errors.add(:platform_admin, :invalid) unless platform_admin_mfa_configured?
    end
end
