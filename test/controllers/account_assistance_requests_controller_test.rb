require "test_helper"

class AccountAssistanceRequestsControllerTest < ActionDispatch::IntegrationTest
  test "the form never asks for a password or a proof document" do
    get new_account_assistance_request_path

    assert_response :success
    assert_select "input[type=password]", 0
    assert_select "input[type=file]", 0
    assert_select "input[type=email]", 1
  end

  test "known and unknown addresses receive the same answer and only the contact address is stored" do
    post account_assistance_request_path, params: { contact_email: users(:one).email_address, password: "password" }
    known_location = response.location
    known_flash = flash[:notice]
    post account_assistance_request_path, params: { contact_email: "nobody@example.com" }

    assert_equal known_location, response.location
    assert_equal known_flash, flash[:notice]
    assert_equal %w[one@example.com nobody@example.com].sort, AccountAssistanceRequest.pluck(:contact_email).sort
    assert_equal %w[closed_at contact_email created_at id status updated_at], AccountAssistanceRequest.column_names.sort
  end

  test "requests are limited to one per minute and five per 24 hours for an address" do
    post account_assistance_request_path, params: { contact_email: "limited@example.com" }
    post account_assistance_request_path, params: { contact_email: "limited@example.com" }
    assert_equal 1, AccountAssistanceRequest.where(contact_email: "limited@example.com").count

    4.times do |index|
      AccountAssistanceRequest.create!(contact_email: "limited@example.com", created_at: (index + 2).hours.ago)
    end
    travel_to 2.minutes.from_now do
      post account_assistance_request_path, params: { contact_email: "limited@example.com" }
    end

    assert_equal 5, AccountAssistanceRequest.where(contact_email: "limited@example.com").count
  end

  test "the platform administrator is handled by a separate procedure and nothing is stored" do
    admin = users(:one)
    admin.webauthn_credentials.create!(credential_id: "assistance-credential", public_key: "public-key", name: "Clé")
    MfaRecoveryCode.generate_for!(user: admin)
    PlatformAdminPromotion.call(user: admin)

    post account_assistance_request_path, params: { contact_email: admin.email_address }

    assert_redirected_to new_session_path
    assert_equal 0, AccountAssistanceRequest.count
  end

  test "an invalid address is rejected without storing anything" do
    post account_assistance_request_path, params: { contact_email: "not-an-address" }

    assert_redirected_to new_account_assistance_request_path
    assert_equal 0, AccountAssistanceRequest.count
  end

  test "a signed-in user is sent to the normal email change flow" do
    sign_in_as(users(:one))

    get new_account_assistance_request_path
    assert_redirected_to account_path

    post account_assistance_request_path, params: { contact_email: "someone@example.com" }
    assert_redirected_to account_path
    assert_equal 0, AccountAssistanceRequest.count
  end
end
