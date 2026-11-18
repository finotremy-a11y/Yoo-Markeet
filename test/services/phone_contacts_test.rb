require "test_helper"

class PhoneContactsTest < ActiveSupport::TestCase
  setup do
    @user = users(:one)
    Current.session = @user.sessions.create!
  end

  teardown { Current.reset }

  test "phone is encrypted in storage and saving neither verifies nor consents to SMS" do
    contact = PhoneContacts.update!(actor: @user, phone_number: "+33600000000")
    ciphertext = UserPhoneContact.connection.select_value(
      UserPhoneContact.sanitize_sql_array([ "SELECT phone_number FROM user_phone_contacts WHERE id = ?", contact.id ]))
    assert_not_includes ciphertext, "+33600000000"
    assert_equal "+33600000000", contact.reload.phone_number
    assert_nil contact.verified_at
    assert_nil contact.sms_consent_at
    assert_not NotificationPreferences.enabled?(user: @user, category: "urgent_delivery_sms", channel: "sms")
  end

  test "replacement invalidates verification and version-bound consent but identical save preserves revision" do
    contact = PhoneContacts.update!(actor: @user, phone_number: "+33600000000")
    contact.update!(verified_at: Time.current, sms_consent_at: Time.current, sms_consent_revision: contact.revision)
    unchanged = PhoneContacts.update!(actor: @user, phone_number: "+33600000000")
    assert_equal 1, unchanged.revision
    assert unchanged.verified_at
    replaced = PhoneContacts.update!(actor: @user, phone_number: "+33700000000")
    assert_equal 2, replaced.revision
    assert_nil replaced.verified_at
    assert_nil replaced.sms_consent_at
    assert_nil replaced.sms_consent_revision
  end

  test "invalid inputs and a revoked session do not create or change contacts" do
    [ "0600000000", "+330 600000000", "+0123456789", "+1", "+1234567890123456", "<script>" ].each do |number|
      assert_no_difference "UserPhoneContact.count" do
        assert_raises(ActiveRecord::RecordInvalid) { PhoneContacts.update!(actor: @user, phone_number: number) }
      end
    end
    Current.session.destroy!
    assert_raises(Pundit::NotAuthorizedError) { PhoneContacts.update!(actor: @user, phone_number: "+33600000000") }
  end

  test "database rejects a consent lacking the verified number revision" do
    contact = PhoneContacts.update!(actor: @user, phone_number: "+33600000000")
    assert_raises(ActiveRecord::StatementInvalid) do
      UserPhoneContact.transaction(requires_new: true) do
        contact.update_columns(verified_at: Time.current, sms_consent_at: Time.current, sms_consent_revision: nil)
      end
    end
  end
end
