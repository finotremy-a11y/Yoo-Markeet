# Demande d'assistance d'un compte ordinaire. Elle ne contient que l'adresse de contact : aucune preuve
# ni procédure de vérification n'est codée avant leur validation par le client.
# == Schema Information
#
# Table name: account_assistance_requests
#
#  id            :bigint           not null, primary key
#  closed_at     :datetime
#  contact_email :string           not null
#  status        :string           default("received"), not null
#  created_at    :datetime         not null
#  updated_at    :datetime         not null
#
# Indexes
#
#  idx_on_contact_email_created_at_fee5bbb86a      (contact_email,created_at)
#  index_account_assistance_requests_on_closed_at  (closed_at)
#
class AccountAssistanceRequest < ApplicationRecord
  STATUSES = %w[received closed].freeze

  normalizes :contact_email, with: ->(email) { email&.strip&.downcase }

  validates :contact_email, presence: true, length: { maximum: 254 }, format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :status, inclusion: { in: STATUSES }
  validate :closure_state_is_consistent

  def close!(actor:, at: Time.current)
    RetentionHold.authorize!(actor)
    with_lock do
      if status == "received"
        raise ArgumentError, "Closure cannot precede creation" if at < created_at

        update!(status: "closed", closed_at: at)
        PlatformAdminAccessLog.record_access!(actor: actor, subject: self, reason: "Account assistance request closure")
      end
    end
  end

  def self.submit(contact_email:, at: Time.current)
    address = contact_email.to_s.strip.downcase
    return :invalid unless address.length <= 254 && URI::MailTo::EMAIL_REGEXP.match?(address)
    return :ignored if User.exists?(email_address: address, platform_admin: true)

    recent = where(contact_email: address, created_at: (at - 24.hours)..at)
    return :ignored if recent.where("created_at > ?", at - 1.minute).exists? || recent.count >= 5

    create!(contact_email: address, created_at: at)
    :received
  end

  private
    def closure_state_is_consistent
      errors.add(:closed_at, :invalid) unless (status == "closed") == closed_at.present?
    end
end
