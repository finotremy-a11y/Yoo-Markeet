require "test_helper"

class SessionsControllerTest < ActionDispatch::IntegrationTest
  setup { @user = User.take }

  test "new" do
    get new_session_path
    assert_response :success
  end

  test "create with valid credentials" do
    post session_path, params: { email_address: @user.email_address, password: "password" }

    assert_redirected_to root_path
    assert cookies[:session_id]
    assert_not_includes Session.column_names, "ip_address"
  end

  test "create with invalid credentials" do
    post session_path, params: { email_address: @user.email_address, password: "wrong" }

    assert_redirected_to new_session_path
    assert_nil cookies[:session_id]
  end

  test "destroy" do
    sign_in_as(User.take)

    delete session_path

    assert_redirected_to new_session_path
    assert_empty cookies[:session_id]
  end

  test "ordinary sessions expire after 30 days even with activity" do
    sign_in_as(@user)
    session = Current.session
    session.update!(created_at: 30.days.ago + 1.minute)
    get account_path
    assert_response :success

    session.update!(created_at: 30.days.ago)
    Current.reset
    get account_path
    assert_redirected_to new_session_path
    assert_not Session.exists?(session.id)
  end

  test "administrator sessions expire after inactivity and require MFA again" do
    @user.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "public-key", name: "Clé")
    MfaRecoveryCode.generate_for!(user: @user)
    PlatformAdminPromotion.call(user: @user)
    sign_in_as(@user)
    session = Current.session
    session.update!(mfa_verified_at: Time.current, last_activity_at: 30.minutes.ago)
    Current.reset

    get account_path
    assert_redirected_to new_session_path
    assert_not Session.exists?(session.id)
    post session_path, params: { email_address: @user.email_address, password: "password" }
    assert_redirected_to new_platform_mfa_session_path
  end

  test "administrator session expires at 12 hours despite recent activity" do
    @user.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "public-key", name: "Clé")
    MfaRecoveryCode.generate_for!(user: @user)
    PlatformAdminPromotion.call(user: @user)
    sign_in_as(@user)
    session = Current.session
    session.update!(created_at: 12.hours.ago, mfa_verified_at: Time.current, last_activity_at: Time.current)
    Current.reset

    get account_path
    assert_redirected_to new_session_path
    assert_not Session.exists?(session.id)
  end

  test "administrator activity refreshes the idle deadline without extending the absolute deadline" do
    @user.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "public-key", name: "Clé")
    MfaRecoveryCode.generate_for!(user: @user)
    PlatformAdminPromotion.call(user: @user)
    sign_in_as(@user)
    session = Current.session
    session.update!(created_at: 11.hours.ago, mfa_verified_at: Time.current, last_activity_at: 29.minutes.ago)
    Current.reset

    get account_path
    assert_response :success
    assert_in_delta Time.current.to_f, session.reload.last_activity_at.to_f, 2
    travel 1.hour
    Current.reset
    get account_path
    assert_redirected_to new_session_path
  end
end
