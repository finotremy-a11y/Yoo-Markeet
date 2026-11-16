require "test_helper"

class AccountPolicyTest < ActiveSupport::TestCase
  test "a user can only access their own active account" do
    user = users(:one)
    other_user = users(:two)

    assert AccountPolicy.new(user, user).show?
    assert AccountPolicy.new(user, user).update?
    assert_not AccountPolicy.new(user, other_user).show?
    assert_not AccountPolicy.new(user, other_user).update?
  end

  test "closed accounts and platform administrator accounts cannot use ordinary closure" do
    user = users(:one)
    user.update!(account_closed_at: Time.current)
    assert_not AccountPolicy.new(user, user).show?

    admin = users(:two)
    admin.webauthn_credentials.create!(credential_id: "policy-admin-credential", public_key: "public-key", name: "Ordinateur")
    MfaRecoveryCode.generate_for!(user: admin)
    PlatformAdminPromotion.call(user: admin)
    assert_not AccountPolicy.new(admin, admin).destroy?
  end
end
