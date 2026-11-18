require "test_helper"

class PasswordsControllerTest < ActionDispatch::IntegrationTest
  setup { @user = User.take }

  test "new" do
    get new_password_path
    assert_response :success
  end

  test "create" do
    post passwords_path, params: { email_address: @user.email_address }
    assert_enqueued_email_with PasswordsMailer, :reset, args: [ @user ]
    assert_redirected_to new_session_path

    follow_redirect!
    assert_notice "e-mail de réinitialisation a été envoyé"
  end

  test "create for an unknown user redirects but sends no mail" do
    post passwords_path, params: { email_address: "missing-user@example.com" }
    assert_enqueued_emails 0
    assert_redirected_to new_session_path

    follow_redirect!
    assert_notice "e-mail de réinitialisation a été envoyé"
  end

  test "legacy settings never disable reset email or its private app projection" do
    @user.update!(service_email_notifications: false)
    assert_enqueued_email_with PasswordsMailer, :reset, args: [ @user ] do
      post passwords_path, params: { email_address: @user.email_address }
    end
    event = ServiceNotificationEvent.find_by!(user: @user, kind: "password_reset_requested")
    assert PersonalNotification.exists?(user: @user, kind: "security", service_notification_event: event)
  end

  test "unverified account receives the same response but no reset email" do
    unverified = User.create!(email_address: "unverified-reset@example.com", password: "password", password_confirmation: "password")

    post passwords_path, params: { email_address: unverified.email_address }

    assert_enqueued_emails 0
    assert_redirected_to new_session_path
  end

  test "password reset token is valid before 24 hours and expired afterward" do
    token = @user.password_reset_token

    travel_to 23.hours.from_now do
      get edit_password_path(token)
      assert_response :success
    end
    travel_to 25.hours.from_now do
      get edit_password_path(token)
      assert_redirected_to new_password_path
    end
  end

  test "edit" do
    get edit_password_path(@user.password_reset_token)
    assert_response :success
  end

  test "edit with invalid password reset token" do
    get edit_password_path("invalid token")
    assert_redirected_to new_password_path

    follow_redirect!
    assert_alert "lien de réinitialisation est invalide"
  end

  test "update" do
    @user.sessions.create!
    token = @user.password_reset_token
    assert_changes -> { @user.reload.password_digest } do
      put password_path(token), params: { password: "new", password_confirmation: "new" }
      assert_redirected_to new_session_path
    end

    follow_redirect!
    assert_notice "mot de passe a été réinitialisé"
    assert_empty @user.sessions
    event = ServiceNotificationEvent.find_by!(user: @user, kind: "password_changed")
    assert PersonalNotification.exists?(user: @user, kind: "security", service_notification_event: event)
    assert_enqueued_with(job: ServiceNotificationEmailJob, args: [ event.id ])
    put password_path(token), params: { password: "new", password_confirmation: "new" }
    assert_redirected_to new_password_path
  end

  test "update with non matching passwords" do
    token = @user.password_reset_token
    assert_no_changes -> { @user.reload.password_digest } do
      put password_path(token), params: { password: "no", password_confirmation: "match" }
      assert_redirected_to edit_password_path(token)
    end

    follow_redirect!
    assert_alert "mots de passe ne correspondent pas"
  end

  private
    def assert_notice(text)
      assert_select "#notice", /#{text}/
    end

    def assert_alert(text)
      assert_select "#alert", /#{text}/
    end

  test "password reset link cannot be replayed after the password changed" do
    token = @user.password_reset_token

    put password_path(token), params: { password: "new-password", password_confirmation: "new-password" }
    assert_redirected_to new_session_path

    get edit_password_path(token)
    assert_redirected_to new_password_path

    put password_path(token), params: { password: "other-password", password_confirmation: "other-password" }
    assert_redirected_to new_password_path
    assert User.authenticate_by(email_address: @user.email_address, password: "new-password")
  end

  test "a secondary address alone cannot request a password reset" do
    @user.update!(secondary_email_address: "secondary@example.com", secondary_email_verified_at: Time.current)

    perform_enqueued_jobs do
      post passwords_path, params: { email_address: "secondary@example.com" }
    end

    assert_redirected_to new_session_path
    assert_empty ActionMailer::Base.deliveries
  end
end
