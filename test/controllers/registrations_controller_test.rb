require "test_helper"

class RegistrationsControllerTest < ActionDispatch::IntegrationTest
  test "registration remains unverified while sign-in and public confirmation page are available" do
    assert_difference "User.count", 1 do
      perform_enqueued_jobs do
        post registration_path, params: {
          registration: {
            email_address: "new@example.com",
            password: "password",
            password_confirmation: "password"
          }
        }
      end
    end

    user = User.find_by!(email_address: "new@example.com")
    assert_nil user.email_verified_at
    assert_in_delta 30.days.from_now.to_i, user.unverified_account_expires_at.to_i, 5
    assert_equal 1, AccountEmailDelivery.where(user:, purpose: "email_verification").count

    email = ActionMailer::Base.deliveries.last
    token = email.text_part.body.decoded[/email_verifications\/([^?\s<"]+)/, 1]
    assert token.present?

    post session_path, params: { email_address: user.email_address, password: "password" }
    assert_redirected_to root_path
    assert_equal 1, user.sessions.count

    get email_verification_path(token: token)
    assert_response :success
    assert_not user.reload.email_verified?

    patch confirm_email_verification_path(token: token)
    assert_redirected_to account_path
    assert user.reload.email_verified?
    assert_nil user.email_verification_token_digest
    assert_nil user.unverified_account_expires_at

    patch confirm_email_verification_path(token: token)
    assert_redirected_to new_session_path
  end

  test "verification token expires after 24 hours" do
    user = User.create!(
      email_address: "expired@example.com",
      password: "password",
      password_confirmation: "password",
      unverified_account_expires_at: 20.days.from_now,
      email_verification_token_digest: Digest::SHA256.hexdigest("expired-token"),
      email_verification_token_expires_at: 24.hours.ago
    )

    patch confirm_email_verification_path(token: "expired-token")

    assert_redirected_to new_session_path
    assert_not user.reload.email_verified?
  end

  test "resending verification does not extend the 30 day retention deadline" do
    user = User.create!(
      email_address: "resend@example.com",
      password: "password",
      password_confirmation: "password",
      unverified_account_expires_at: 15.days.from_now
    )
    sign_in_as(user)
    deadline = user.unverified_account_expires_at

    perform_enqueued_jobs do
      post resend_email_verification_path
    end
    assert_equal deadline, user.reload.unverified_account_expires_at
    assert_equal 1, ActionMailer::Base.deliveries.count

    post resend_email_verification_path
    assert_equal 1, ActionMailer::Base.deliveries.count
  end

  test "verification links are invalid once the unverified account has been purged" do
    User.create!(
      email_address: "purged@example.com",
      password: "password",
      password_confirmation: "password",
      unverified_account_expires_at: 1.second.ago,
      email_verification_token_digest: Digest::SHA256.hexdigest("purged-link"),
      email_verification_token_expires_at: 12.hours.from_now
    )

    PurgeUnverifiedAccountsJob.perform_now(at: Time.current)
    patch confirm_email_verification_path(token: "purged-link")

    assert_redirected_to new_session_path
    assert_nil User.find_by(email_address: "purged@example.com")
  end
end
