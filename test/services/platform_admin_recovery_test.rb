require "test_helper"

class PlatformAdminRecoveryTest < ActiveSupport::TestCase
  include ActionMailer::TestHelper

  setup do
    @admin = users(:one)
    @admin.update!(secondary_email_address: "secondary-admin@example.com", secondary_email_verified_at: Time.current)
    @admin.webauthn_credentials.create!(credential_id: "old-credential", public_key: "public-key", name: "Perdue")
    @old_codes = MfaRecoveryCode.generate_for!(user: @admin)
    PlatformAdminPromotion.call(user: @admin)
    @admin.sessions.create!(mfa_verified_at: Time.current)
  end

  test "manual recovery revokes the role, sessions and every previous factor and records a minimal event" do
    assert_enqueued_emails 2 do
      PlatformAdminRecovery.call(user: @admin, verified_by: "Personne de confiance désignée")
    end

    @admin.reload
    assert_not @admin.platform_admin?
    assert_empty @admin.sessions
    assert_empty @admin.webauthn_credentials
    assert_empty @admin.mfa_recovery_codes
    assert_nil @admin.webauthn_user_handle
    assert_not MfaRecoveryCode.consume!(user: @admin, code: @old_codes.first)

    event = SecurityEvent.find_by!(subject_user_id: @admin.id)
    assert_equal "platform_admin_manual_recovery", event.event_type
    assert_equal "Personne de confiance désignée", event.recorded_by
    assert_equal %w[created_at event_type id occurred_at recorded_by subject_user_id updated_at], SecurityEvent.column_names.sort
  end

  test "re-enrollment is required before the administrator role can be granted again" do
    PlatformAdminRecovery.call(user: @admin, verified_by: "Personne de confiance désignée")

    assert_raises(ArgumentError) { PlatformAdminPromotion.call(user: @admin) }

    @admin.webauthn_credentials.create!(credential_id: "new-credential", public_key: "new-key", name: "Nouvelle clé")
    assert_raises(ArgumentError) { PlatformAdminPromotion.call(user: @admin) }

    new_codes = MfaRecoveryCode.generate_for!(user: @admin)
    PlatformAdminPromotion.call(user: @admin)

    assert @admin.reload.platform_admin?
    assert new_codes.none? { |code| @old_codes.include?(code) }
  end

  test "the recovery requires a named independent checker and an administrator account" do
    assert_raises(ArgumentError) { PlatformAdminRecovery.call(user: @admin, verified_by: " ") }
    assert_raises(ArgumentError) { PlatformAdminRecovery.call(user: users(:two), verified_by: "Personne de confiance") }
    assert @admin.reload.platform_admin?
    assert_equal 0, SecurityEvent.count
  end
end
