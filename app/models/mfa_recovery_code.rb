# == Schema Information
#
# Table name: mfa_recovery_codes
#
#  id          :bigint           not null, primary key
#  code_digest :string           not null
#  used_at     :datetime
#  created_at  :datetime         not null
#  updated_at  :datetime         not null
#  user_id     :bigint           not null
#
# Indexes
#
#  index_mfa_recovery_codes_on_code_digest          (code_digest) UNIQUE
#  index_mfa_recovery_codes_on_user_id              (user_id)
#  index_mfa_recovery_codes_on_user_id_and_used_at  (user_id,used_at)
#
# Foreign Keys
#
#  fk_rails_...  (user_id => users.id)
#
class MfaRecoveryCode < ApplicationRecord
  belongs_to :user

  validates :code_digest, presence: true, uniqueness: true

  def self.consume!(user:, code:)
    return false if code.blank?

    consumed = false
    user.with_lock do
      candidate = user.mfa_recovery_codes.find_by(code_digest: digest_for(code), used_at: nil)
      if candidate
        candidate.update!(used_at: Time.current)
        consumed = true
      end
    end
    consumed
  end

  def self.generate_for!(user:)
    raise ArgumentError, "A passkey must be registered before recovery codes are generated" unless user.webauthn_credentials.exists?

    codes = Array.new(10) { SecureRandom.base58(12).upcase }
    user.with_lock do
      user.mfa_recovery_codes.delete_all
      codes.each do |code|
        create!(user:, code_digest: digest_for(code))
      end
    end
    codes
  end

  def self.digest_for(code)
    OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base, code)
  end
  private_class_method :digest_for
end
