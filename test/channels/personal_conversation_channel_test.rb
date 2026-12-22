require "test_helper"

class PersonalConversationChannelTest < ActionCable::Channel::TestCase
  setup do
    @owner = User.create!(email_address: "personal-cable-owner@example.com", password: "password",
      email_verified_at: Time.current, seller: true)
    @member = User.create!(email_address: "personal-cable-member@example.com", password: "password", email_verified_at: Time.current)
    @new_member = User.create!(email_address: "personal-cable-new@example.com", password: "password", email_verified_at: Time.current)
    @outsider = User.create!(email_address: "personal-cable-outside@example.com", password: "password", email_verified_at: Time.current)
    application = SellerApplication.create!(user: @owner, status: "accepted")
    @shop = Shop.create!(user: @owner, seller_application: application, name: "Boutique Cable")
    ActsAsTenant.with_tenant(@shop) do
      @group = Group.create!(name: "Groupe Cable")
      @membership = @group.group_memberships.create!(user: @member, role: "primary", joined_at: 3.days.ago)
      @new_membership = @group.group_memberships.create!(user: @new_member, role: "member", joined_at: 1.day.ago)
      @group.update!(status: "active")
    end
    Current.session = @owner.sessions.create!
    @group_conversation = ConversationWorkflow.create!(actor: @owner, scope_kind: "group", group: @group, shop: @shop,
      subject: "Groupe")
    @direct = ConversationWorkflow.create!(actor: @owner, scope_kind: "direct", recipient: @member, subject: "Direct")
    @session = @member.sessions.create!
    Current.reset
    stub_connection current_user: @member, current_session_id: @session.id
  end

  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "direct subscription is scoped and a revoked participant receives no signal" do
    subscribe conversation_id: @direct.id
    assert subscription.confirmed?
    subscription.send(:deliver_refresh)
    assert_equal({ "type" => "refresh" }, transmissions.last)
    connection.define_singleton_method(:close) { @closed = true }
    connection.define_singleton_method(:closed?) { @closed }
    @direct.conversation_participants.find_by!(user: @member).update!(revoked_at: Time.current)
    subscription.send(:deliver_refresh)
    assert_equal 1, transmissions.size
    assert connection.closed?

    stub_connection current_user: @outsider, current_session_id: @outsider.sessions.create!.id
    subscribe conversation_id: @direct.id
    assert subscription.rejected?
  end

  test "group events are routed only to eligible membership periods" do
    old_key = PersonalConversationChannel.group_membership_key(@group_conversation.id, @membership)
    new_key = PersonalConversationChannel.group_membership_key(@group_conversation.id, @new_membership)
    owner_key = [ @group_conversation.id, @owner.id, "owner" ]
    old_message = nil
    assert_broadcast_on old_key, { type: "refresh" } do
      assert_no_broadcasts new_key do
        assert_broadcast_on owner_key, { type: "refresh" } do
          old_message = @group_conversation.messages.create!(author: @owner, body: "Avant adhésion", idempotency_key: "old",
            status: "published", published_at: 2.days.ago)
        end
      end
    end

    assert_no_broadcasts new_key do
      assert_broadcast_on old_key, { type: "refresh" } do
        old_message.update!(status: "hidden")
      end
    end

    assert_broadcast_on new_key, { type: "refresh" } do
      @group_conversation.messages.create!(author: @owner, body: "Après adhésion", idempotency_key: "new",
        status: "published", published_at: Time.current)
    end

    assert_no_broadcasts new_key do
      assert_broadcast_on old_key, { type: "refresh" } do
        @group_conversation.messages.create!(author: @member, body: "Pièce en attente", idempotency_key: "pending",
          status: "pending_scan", published_at: nil)
      end
    end
  end

  test "support subscription is limited to participants" do
    admin = User.create!(email_address: "personal-cable-admin@example.com", password: "password", email_verified_at: Time.current)
    admin.update_columns(platform_admin: true)
    support = Conversation.create!(created_by: @member, scope_kind: "support", subject: "Support")
    [ @member, admin ].each { |user| support.conversation_participants.create!(user:, joined_at: Time.current) }
    subscribe conversation_id: support.id
    assert subscription.confirmed?
    assert_has_stream_for [ support.id, @member.id ]
    assert_broadcast_on [ support.id, @member.id ], { type: "refresh" } do
      support.messages.create!(author: admin, body: "Réponse", idempotency_key: "support",
        status: "published", published_at: Time.current)
    end
    stub_connection current_user: @outsider, current_session_id: @outsider.sessions.create!.id
    subscribe conversation_id: support.id
    assert subscription.rejected?
  end

  test "changed membership period stops a previously subscribed connection" do
    subscribe conversation_id: @group_conversation.id
    assert subscription.confirmed?
    assert_has_stream_for PersonalConversationChannel.group_membership_key(@group_conversation.id, @membership)
    connection.define_singleton_method(:close) { @closed = true }
    connection.define_singleton_method(:closed?) { @closed }
    ActsAsTenant.with_tenant(@shop) { @membership.update!(joined_at: Time.current) }
    subscription.send(:deliver_refresh)
    assert_empty transmissions
    assert connection.closed?
    assert_no_streams
  end

  test "administrators do not use the personal channel" do
    @member.update_columns(platform_admin: true)
    subscribe conversation_id: @direct.id
    assert subscription.rejected?
  end

  test "disabling realtime stops delivery on an existing subscription" do
    subscribe conversation_id: @direct.id
    assert subscription.confirmed?
    connection.define_singleton_method(:close) { @closed = true }
    connection.define_singleton_method(:closed?) { @closed }
    Rails.configuration.x.shop_conversation_cable_enabled = false
    subscription.send(:deliver_refresh)
    assert_empty transmissions
    assert connection.closed?
    assert_no_streams
  ensure
    Rails.configuration.x.shop_conversation_cable_enabled = true
  end
end
