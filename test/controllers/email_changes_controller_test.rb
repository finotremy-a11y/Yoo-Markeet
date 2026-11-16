require "test_helper"

class EmailChangesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
    sign_in_as(@user)
  end

  test "primary address stays active until the new address confirms and other sessions are revoked" do
    old_address = @user.email_address
    current_session_id = Current.session.id
    other_session = @user.sessions.create!

    perform_enqueued_jobs do
      post email_changes_path, params: { email_address: "new-primary@example.com", current_password: "password" }
    end

    assert_redirected_to account_path
    @user.reload
    assert_equal old_address, @user.email_address
    assert_equal "new-primary@example.com", @user.pending_email_address
    assert_equal 1, ActionMailer::Base.deliveries.count { |email| email.to == [ "new-primary@example.com" ] }
    assert_equal 1, ActionMailer::Base.deliveries.count { |email| email.to == [ old_address ] }

    email = ActionMailer::Base.deliveries.find { |message| message.to == [ "new-primary@example.com" ] }
    token = email.text_part.body.decoded[%r{/email_changes/([^?\s"<]+)}, 1]
    assert token.present?

    get email_change_path(token: token)
    assert_response :success
    assert_equal old_address, @user.reload.email_address

    perform_enqueued_jobs do
      patch email_change_path(token: token)
    end

    assert_redirected_to account_path
    @user.reload
    assert_equal "new-primary@example.com", @user.email_address
    assert_nil @user.pending_email_address
    assert @user.email_verified_at
    assert Session.exists?(id: current_session_id)
    assert_not Session.exists?(id: other_session.id)
    assert_equal 1, ActionMailer::Base.deliveries.count { |email| email.to == [ old_address ] && email.subject == I18n.t("mailers.account.email_change_completed.subject") }

    patch email_change_path(token: token)
    assert_redirected_to new_session_path
  end

  test "expired email change token cannot replace the original address" do
    token = "expired-email-change"
    @user.update!(
      pending_email_address: "expired-new@example.com",
      email_change_token_digest: Digest::SHA256.hexdigest(token),
      email_change_token_expires_at: 24.hours.ago
    )

    patch email_change_path(token: token)

    assert_redirected_to new_session_path
    assert_equal "one@example.com", @user.reload.email_address
  end

  test "wrong current password does not create an email change request" do
    post email_changes_path, params: { email_address: "new-primary@example.com", current_password: "wrong" }

    assert_redirected_to account_path
    assert_nil @user.reload.pending_email_address
    assert_empty ActionMailer::Base.deliveries
  end
end
