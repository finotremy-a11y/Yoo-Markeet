require "test_helper"

# == Schema Information
#
# Table name: platform_admin_access_logs
#
#  id           :bigint           not null, primary key
#  reason       :string           not null
#  subject_type :string           not null
#  created_at   :datetime         not null
#  actor_id     :bigint           not null
#  subject_id   :string           not null
#
# Indexes
#
#  index_platform_admin_access_logs_on_actor_id  (actor_id)
#  index_platform_admin_access_logs_on_subject   (subject_type,subject_id,created_at)
#
# Foreign Keys
#
#  fk_rails_...  (actor_id => users.id)
#
class PlatformAdminAccessLogTest < ActiveSupport::TestCase
  setup do
    @admin = users(:one)
    @admin.webauthn_credentials.create!(credential_id: "audit-admin-credential", public_key: "public-key", name: "Ordinateur")
    MfaRecoveryCode.generate_for!(user: @admin)
    PlatformAdminPromotion.call(user: @admin)
    Current.session = @admin.sessions.create!(mfa_verified_at: Time.current)
  end

  teardown do
    Current.reset
  end

  test "records actor, subject, reason and time without IP or viewed content" do
    subject = users(:two)
    log = PlatformAdminAccessLog.record_access!(actor: @admin, subject: subject, reason: "Support request 42")

    assert_equal @admin.id, log.actor_id
    assert_equal "User", log.subject_type
    assert_equal subject.id.to_s, log.subject_id
    assert_equal "Support request 42", log.reason
    assert log.created_at
    assert_not_includes PlatformAdminAccessLog.column_names, "ip_address"
    assert_not_includes PlatformAdminAccessLog.column_names, "content"
  end

  test "rejects a verified session belonging to a different user" do
    other_user_session = users(:two).sessions.create!(mfa_verified_at: Time.current)
    Current.session = other_user_session

    assert_raises(SecurityError) do
      PlatformAdminAccessLog.record_access!(actor: @admin, subject: users(:two), reason: "Reason")
    end
  end
end
