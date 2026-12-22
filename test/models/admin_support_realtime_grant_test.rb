require "test_helper"

class AdminSupportRealtimeGrantTest < ActiveSupport::TestCase
  setup do
    @original_opt_in = ENV["ADMIN_SUPPORT_GRANT_CLEANUP_ISOLATED_TEST"]
    ENV["ADMIN_SUPPORT_GRANT_CLEANUP_ISOLATED_TEST"] = "1"
    @admin = User.create!(email_address: "grant-cleanup-admin@example.com", password: "password",
      email_verified_at: Time.current)
    @admin.update_columns(platform_admin: true)
    @customer = User.create!(email_address: "grant-cleanup-customer@example.com", password: "password",
      email_verified_at: Time.current)
    @session = @admin.sessions.create!(mfa_verified_at: Time.current, last_activity_at: Time.current)
    @conversation = Conversation.create!(scope_kind: "support", subject: "Support", created_by: @customer)
  end

  teardown do
    ENV["ADMIN_SUPPORT_GRANT_CLEANUP_ISOLATED_TEST"] = @original_opt_in
  end

  test "deletes only expired grants without changing the business audit" do
    freeze_time do
      expired = AdminSupportRealtimeGrant.create!(session: @session, conversation: @conversation, generation: 1,
        expires_at: 1.second.ago)
      boundary_conversation = Conversation.create!(scope_kind: "support", subject: "Boundary", created_by: @customer)
      boundary = AdminSupportRealtimeGrant.create!(session: @session, conversation: boundary_conversation, generation: 1,
        expires_at: Time.current)
      active_conversation = Conversation.create!(scope_kind: "support", subject: "Active", created_by: @customer)
      active = AdminSupportRealtimeGrant.create!(session: @session, conversation: active_conversation, generation: 1,
        expires_at: 1.second.from_now)
      log = PlatformAdminAccessLog.create!(actor: @admin, subject_type: "Conversation",
        subject_id: @conversation.id.to_s, reason: "Support")
      audit = log.attributes

      assert_equal 2, AdminSupportRealtimeGrant.delete_expired!
      assert_not AdminSupportRealtimeGrant.exists?(expired.id)
      assert_not AdminSupportRealtimeGrant.exists?(boundary.id)
      assert AdminSupportRealtimeGrant.exists?(active.id)
      assert_equal audit, log.reload.attributes
      assert_equal 0, AdminSupportRealtimeGrant.delete_expired!
    end
  end

  test "cleanup refuses to run without the isolated test opt-in or with the feature disabled" do
    ENV.delete("ADMIN_SUPPORT_GRANT_CLEANUP_ISOLATED_TEST")
    assert_raises(SecurityError) { AdminSupportRealtimeGrant.delete_expired! }

    ENV["ADMIN_SUPPORT_GRANT_CLEANUP_ISOLATED_TEST"] = "1"
    previous_enabled = Rails.configuration.x.admin_support_realtime_enabled
    Rails.configuration.x.admin_support_realtime_enabled = false
    assert_raises(SecurityError) { AdminSupportRealtimeGrant.delete_expired! }
  ensure
    Rails.configuration.x.admin_support_realtime_enabled = previous_enabled unless previous_enabled.nil?
  end
end
