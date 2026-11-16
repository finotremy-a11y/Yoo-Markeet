require "test_helper"

class PlatformMfaSessionsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @admin = users(:one)
    @admin.webauthn_credentials.create!(credential_id: "admin-credential", public_key: "public-key", name: "Ordinateur")
    @recovery_codes = MfaRecoveryCode.generate_for!(user: @admin)
    PlatformAdminPromotion.call(user: @admin)
  end

  test "platform administrator password login requires a one-time MFA recovery code" do
    assert_no_difference "Session.count" do
      post session_path, params: { email_address: @admin.email_address, password: "password" }
    end
    assert_redirected_to new_platform_mfa_session_path
    assert_nil cookies[:session_id]

    post platform_mfa_session_path, params: { recovery_code: @recovery_codes.first }

    assert_redirected_to root_path
    authenticated_session = @admin.sessions.order(:created_at).last
    assert authenticated_session.mfa_verified_at
    assert_not MfaRecoveryCode.consume!(user: @admin, code: @recovery_codes.first)
  end

  test "administrator cannot recover through the email-only password reset" do
    post passwords_path, params: { email_address: @admin.email_address }

    assert_redirected_to new_session_path
    assert_empty ActionMailer::Base.deliveries
  end

  test "an administrator session without a completed MFA challenge is rejected" do
    sign_in_as(@admin)
    Current.reset

    get account_path

    assert_redirected_to new_session_path
    assert_empty @admin.reload.sessions
  end

  test "database and promotion service prevent a second platform administrator" do
    other_user = users(:two)
    other_user.webauthn_credentials.create!(credential_id: "second-admin-credential", public_key: "public-key", name: "Téléphone")
    MfaRecoveryCode.generate_for!(user: other_user)

    assert_raises(ActiveRecord::RecordNotUnique) do
      PlatformAdminPromotion.call(user: other_user)
    end
    assert_not other_user.reload.platform_admin?
  end
end
