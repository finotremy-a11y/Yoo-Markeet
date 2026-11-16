require "test_helper"

class PasskeysControllerTest < ActionDispatch::IntegrationTest
  test "enrollment options require the account password and use a non-email user handle" do
    user = users(:one)
    sign_in_as(user)

    post options_passkeys_path, params: { current_password: "password" }, as: :json

    assert_response :success
    options = response.parsed_body
    assert options["challenge"].present?
    assert options.dig("user", "id").present?
    assert_not_equal user.email_address, options.dig("user", "id")
    assert user.reload.webauthn_user_handle.present?
  end

  test "incorrect password prevents creating an enrollment challenge" do
    sign_in_as(users(:one))

    post options_passkeys_path, params: { current_password: "wrong" }, as: :json

    assert_response :unprocessable_entity
    assert_equal 0, users(:one).webauthn_credentials.count
  end

  test "passkeys are unavailable before email verification" do
    user = User.create!(email_address: "passkey-unverified@example.com", password: "password", password_confirmation: "password")
    sign_in_as(user)

    post options_passkeys_path, params: { current_password: "password" }, as: :json

    assert_response :forbidden
    assert_empty user.webauthn_credentials
  end
end
