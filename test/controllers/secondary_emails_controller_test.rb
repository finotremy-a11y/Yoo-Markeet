require "test_helper"

class SecondaryEmailsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
    sign_in_as(@user)
  end

  test "secondary address requires confirmation and is not a recovery address" do
    perform_enqueued_jobs do
      post secondary_email_path, params: {
        secondary_email_address: "alerts@example.net",
        current_password: "password"
      }
    end

    assert_redirected_to account_path
    @user.reload
    assert_nil @user.secondary_email_address
    assert_equal "alerts@example.net", @user.pending_secondary_email_address

    email = ActionMailer::Base.deliveries.find { |message| message.to == [ "alerts@example.net" ] }
    token = email.text_part.body.decoded[%r{/secondary_emails/([^?\s"<]+)}, 1]
    assert token.present?

    get secondary_email_confirmation_path(token: token)
    assert_response :success
    assert_equal [ @user.email_address ], @user.alert_email_addresses
    patch confirm_secondary_email_path(token: token)
    assert_redirected_to account_path
    @user.reload
    assert_equal "alerts@example.net", @user.secondary_email_address
    assert @user.secondary_email_verified_at

    @user.reload
    assert_equal [ @user.email_address, "alerts@example.net" ], @user.alert_email_addresses
    ActionMailer::Base.deliveries.clear
    post passwords_path, params: { email_address: "alerts@example.net" }
    assert_redirected_to new_session_path
    assert_empty ActionMailer::Base.deliveries
  end

  test "secondary address cannot be the primary login address" do
    post secondary_email_path, params: { secondary_email_address: @user.email_address, current_password: "password" }

    assert_redirected_to account_path
    assert_nil @user.reload.pending_secondary_email_address
    assert_empty ActionMailer::Base.deliveries
  end
end
