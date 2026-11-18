require "test_helper"

class PhoneContactsControllerTest < ActionDispatch::IntegrationTest
  test "submitted phone numbers are absent from actual SQL logs and filtered from request parameters" do
    sign_in_as(users(:one))
    output = StringIO.new
    previous_logger = ActiveRecord::Base.logger
    ActiveRecord::Base.logger = ActiveSupport::Logger.new(output, level: :debug)
    patch phone_contact_path, params: { phone_contact: { phone_number: "+33687654321" } }
    assert_redirected_to phone_contact_path
    assert_not_includes output.string, "+33687654321"
    filtered = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
      .filter("phone_contact" => { "phone_number" => "+33687654321" })
    assert_equal "[FILTERED]", filtered["phone_contact"]
  ensure
    ActiveRecord::Base.logger = previous_logger
  end

  test "missing encryption configuration fails explicitly without storing or echoing the submitted number" do
    sign_in_as(users(:one))
    original_key = ActiveRecord::Encryption.config.primary_key
    ActiveRecord::Encryption.config.primary_key = nil
    get phone_contact_path
    assert_response :success
    assert_select "input[name='phone_contact[phone_number]']", count: 0
    assert_no_difference "UserPhoneContact.count" do
      patch phone_contact_path, params: { phone_contact: { phone_number: "+33612345678" } }
    end
    assert_response :service_unavailable
    assert_includes response.body, I18n.t("phone_contacts.encryption_unavailable")
    assert_not_includes response.body, "+33612345678"
  ensure
    ActiveRecord::Encryption.config.primary_key = original_key
  end

  test "phone pages are private, masked and cannot activate verification or consent through submitted fields" do
    user = users(:one)
    sign_in_as(user)
    patch phone_contact_path, params: { phone_contact: {
      phone_number: "+33612345678", user_id: users(:two).id, verified_at: Time.current,
      sms_consent_at: Time.current, sms_consent_revision: 1
    } }
    assert_redirected_to phone_contact_path
    contact = UserPhoneContact.find_by!(user:)
    assert_nil contact.verified_at
    assert_nil contact.sms_consent_at
    assert_nil UserPhoneContact.find_by(user: users(:two))
    get phone_contact_path
    assert_response :success
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_not_includes response.body, "+33612345678"
    assert_select "input[name='phone_contact[phone_number]'][value]", count: 0
    sign_in_as(users(:two))
    get phone_contact_path
    assert_response :success
    assert_not_includes response.body, "••••"
  end
end
