require "test_helper"

class SellerApplicationsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
    sign_in_as(@user)
  end

  teardown do
    Current.reset
  end

  test "verified user can create a numbered draft application" do
    post seller_application_path, params: {
      seller_application_version: { business_name: "Ferme des collines" }
    }

    assert_redirected_to edit_seller_application_path
    application = @user.reload.seller_application
    assert application.draft?
    assert_equal 1, application.current_version.version_number
    assert_equal @user.email_address, application.current_version.contact_email
    assert_equal "draft_created", application.events.last.event_type
  end

  test "incomplete application cannot be submitted" do
    post seller_application_path, params: { seller_application_version: { business_name: "Ferme des collines" } }
    assert_redirected_to edit_seller_application_path

    post submit_seller_application_path

    assert_response :unprocessable_entity
    assert @user.reload.seller_application.draft?
    assert_not @user.seller?
  end

  test "application edits are attributed in the dossier history" do
    post seller_application_path, params: { seller_application_version: { business_name: "Ferme des collines" } }
    application = @user.reload.seller_application

    patch seller_application_path, params: { seller_application_version: { business_name: "Nouvelle ferme" } }

    assert_redirected_to edit_seller_application_path
    event = application.events.last
    assert_equal "application_updated", event.event_type
    assert_equal @user, event.actor
    assert_equal application.current_version, event.seller_application_version
    assert event.occurred_at
  end

  test "unverified account cannot start a seller application" do
    sign_out
    unverified_user = User.create!(email_address: "unverified-seller@example.com", password: "password", password_confirmation: "password")
    sign_in_as(unverified_user)

    get new_seller_application_path

    assert_response :forbidden
  end
end
