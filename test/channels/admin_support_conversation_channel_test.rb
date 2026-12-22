require "test_helper"

class AdminSupportConversationChannelTest < ActionCable::Channel::TestCase
  setup do
    @admin = User.create!(email_address: "admin-live@example.com", password: "password", email_verified_at: Time.current)
    @admin.update_columns(platform_admin: true)
    @customer = User.create!(email_address: "admin-live-customer@example.com", password: "password", email_verified_at: Time.current)
    @session = @admin.sessions.create!(mfa_verified_at: Time.current, last_activity_at: Time.current,
      admin_moderation_generation: 1)
    @conversation = Conversation.create!(scope_kind: "support", subject: "Support", created_by: @customer)
    @grant = AdminSupportRealtimeGrant.create!(session: @session, conversation: @conversation, generation: 1,
      expires_at: 10.minutes.from_now)
    stub_connection current_user: @admin, current_session_id: @session.id
  end

  teardown do
    Current.reset
  end

  test "only an authorized support grant receives a neutral signal" do
    subscribe conversation_id: @conversation.id
    assert subscription.confirmed?
    assert_has_stream_for [ @conversation.id, @session.id, 1 ]
    assert_broadcast_on [ @conversation.id, @session.id, 1 ], { type: "refresh" } do
      @conversation.messages.create!(author: @customer, body: "Contenu privé", idempotency_key: "admin-live",
        published_at: Time.current)
    end
    subscription.send(:deliver_refresh)
    assert_equal({ "type" => "refresh" }, transmissions.last)

    direct = Conversation.create!(scope_kind: "direct", subject: "Direct", created_by: @customer)
    subscribe conversation_id: direct.id
    assert subscription.rejected?
  end

  test "subscription fails closed without a current grant or a verified session" do
    @grant.destroy!
    subscribe conversation_id: @conversation.id
    assert subscription.rejected?

    @grant = AdminSupportRealtimeGrant.create!(session: @session, conversation: @conversation, generation: 1,
      expires_at: 1.second.ago)
    subscribe conversation_id: @conversation.id
    assert subscription.rejected?

    @grant.update!(expires_at: 10.minutes.from_now)
    @session.update!(mfa_verified_at: nil)
    subscribe conversation_id: @conversation.id
    assert subscription.rejected?
  end

  test "subscription is rejected when the test guard is closed" do
    Rails.configuration.x.admin_support_realtime_enabled = false
    subscribe conversation_id: @conversation.id
    assert subscription.rejected?
  ensure
    Rails.configuration.x.admin_support_realtime_enabled = true
  end

  test "disabling admin realtime stops delivery on an existing subscription" do
    subscribe conversation_id: @conversation.id
    assert subscription.confirmed?
    connection.define_singleton_method(:close) { @closed = true }
    connection.define_singleton_method(:closed?) { @closed }
    Rails.configuration.x.admin_support_realtime_enabled = false
    subscription.send(:deliver_refresh)
    assert_empty transmissions
    assert connection.closed?
    assert_no_streams
  ensure
    Rails.configuration.x.admin_support_realtime_enabled = true
  end

  test "generation, role, MFA, expiry and deleted sessions stop transmission" do
    [
      -> { @session.update!(admin_moderation_generation: 2) },
      -> { @admin.update_columns(platform_admin: false) },
      -> { @session.update!(mfa_verified_at: nil) },
      -> { @grant.update!(expires_at: 1.second.ago) },
      -> { @session.destroy! }
    ].each do |revoke|
      @admin.update_columns(platform_admin: true)
      @session = @admin.sessions.create!(mfa_verified_at: Time.current, last_activity_at: Time.current,
        admin_moderation_generation: 1)
      @grant = AdminSupportRealtimeGrant.create!(session: @session, conversation: @conversation, generation: 1,
        expires_at: 10.minutes.from_now)
      stub_connection current_user: @admin, current_session_id: @session.id
      connection.define_singleton_method(:close) { }
      subscribe conversation_id: @conversation.id
      assert subscription.confirmed?
      revoke.call
      subscription.send(:deliver_refresh)
      assert_empty transmissions
      assert_no_streams
    end
  end

  test "storage failure closes access and recovery permits a fresh subscription" do
    subscribe conversation_id: @conversation.id
    assert subscription.confirmed?
    connection.define_singleton_method(:close) { }
    original_lock = AdminSupportRealtimeGrant.method(:lock)
    AdminSupportRealtimeGrant.define_singleton_method(:lock) { raise ActiveRecord::ConnectionNotEstablished }
    begin
      subscription.send(:deliver_refresh)
    ensure
      AdminSupportRealtimeGrant.define_singleton_method(:lock, original_lock)
    end
    assert_empty transmissions
    assert_no_streams

    stub_connection current_user: @admin, current_session_id: @session.id
    subscribe conversation_id: @conversation.id
    assert subscription.confirmed?
    subscription.send(:deliver_refresh)
    assert_equal({ "type" => "refresh" }, transmissions.last)
  end
end
