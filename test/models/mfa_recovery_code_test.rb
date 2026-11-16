require "test_helper"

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
class MfaRecoveryCodeTest < ActiveSupport::TestCase
  setup do
    @user = users(:one)
    @user.webauthn_credentials.create!(credential_id: "recovery-credential", public_key: "public-key", name: "Ordinateur")
    @codes = MfaRecoveryCode.generate_for!(user: @user)
  end

  test "each recovery code works once and other codes stay valid" do
    assert MfaRecoveryCode.consume!(user: @user, code: @codes.first)
    assert_not MfaRecoveryCode.consume!(user: @user, code: @codes.first)
    assert MfaRecoveryCode.consume!(user: @user, code: @codes.second)
    assert_equal 8, @user.mfa_recovery_codes.where(used_at: nil).count
  end

  test "a code belonging to another account is refused" do
    assert_not MfaRecoveryCode.consume!(user: users(:two), code: @codes.first)
    assert_nil @user.mfa_recovery_codes.where.not(used_at: nil).first
  end

  test "codes are stored as digests only and regeneration invalidates the previous set" do
    assert_empty @user.mfa_recovery_codes.pluck(:code_digest) & @codes

    new_codes = MfaRecoveryCode.generate_for!(user: @user)

    assert_not MfaRecoveryCode.consume!(user: @user, code: @codes.first)
    assert MfaRecoveryCode.consume!(user: @user, code: new_codes.first)
  end
end
