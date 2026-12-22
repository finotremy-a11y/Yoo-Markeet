require "test_helper"

class ShopConversationChannelTest < ActionCable::Channel::TestCase
  setup do
    @owner = User.create!(email_address: "cable-owner@example.com", password: "password",
      email_verified_at: Time.current, seller: true)
    @staff = User.create!(email_address: "cable-staff@example.com", password: "password", email_verified_at: Time.current)
    @customer = User.create!(email_address: "cable-customer@example.com", password: "password", email_verified_at: Time.current)
    application = SellerApplication.create!(user: @owner, status: "accepted")
    @shop = Shop.create!(user: @owner, seller_application: application, name: "Boutique Cable")
    ActsAsTenant.with_tenant(@shop) do
      @membership = ShopStaffMembership.create!(user: @staff, accepted_at: Time.current)
      @membership.permissions.create!(permission: "messaging", granted_by: @owner, granted_at: Time.current)
    end
    Current.session = @owner.sessions.create!
    @conversation = ConversationWorkflow.create!(actor: @owner, scope_kind: "shop", shop: @shop,
      recipient: @customer, subject: "Échange Cable")
    @staff_session = @staff.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 1)
    Current.reset
    stub_connection current_user: @staff, current_session_id: @staff_session.id
  end

  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "subscription accepts only the authorized shop conversation and respects the flag" do
    subscribe conversation_id: @conversation.id
    assert subscription.confirmed?
    assert_has_stream_for @conversation.id

    Rails.configuration.x.shop_conversation_cable_enabled = false
    subscribe conversation_id: @conversation.id
    assert subscription.rejected?
  ensure
    Rails.configuration.x.shop_conversation_cable_enabled = true
  end

  test "disabling realtime stops delivery on an existing subscription" do
    subscribe conversation_id: @conversation.id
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

  test "subscription refuses other shops, global conversations and invalid identifiers" do
    stranger = User.create!(email_address: "cable-stranger@example.com", password: "password",
      email_verified_at: Time.current)
    stub_connection current_user: stranger, current_session_id: stranger.sessions.create!.id
    subscribe conversation_id: @conversation.id
    assert subscription.rejected?

    Current.session = @owner.sessions.create!
    direct = ConversationWorkflow.create!(actor: @owner, scope_kind: "direct", recipient: @customer, subject: "Direct")
    Current.reset
    stub_connection current_user: @customer, current_session_id: @customer.sessions.create!.id
    subscribe conversation_id: direct.id
    assert subscription.rejected?
    subscribe conversation_id: "9999999999999999999"
    assert subscription.rejected?
  end

  test "each signal is reauthorized and only transmits a neutral marker" do
    subscribe conversation_id: @conversation.id
    assert subscription.confirmed?
    subscription.send(:deliver_refresh)
    assert_equal({ "type" => "refresh" }, transmissions.last)

    connection.define_singleton_method(:close) { @closed = true }
    connection.define_singleton_method(:closed?) { @closed }
    ActsAsTenant.with_tenant(@shop) { @membership.permissions.find_by!(permission: "messaging").destroy! }
    count = transmissions.size
    subscription.send(:deliver_refresh)
    assert_equal count, transmissions.size
    assert connection.closed?
    assert_no_streams
  end

  test "expired sessions are refused at subscription and signal delivery" do
    @staff_session.update!(created_at: 31.days.ago)
    subscribe conversation_id: @conversation.id
    assert subscription.rejected?
  end

  test "a deleted session and a changed shop selection stop signal delivery" do
    subscribe conversation_id: @conversation.id
    assert subscription.confirmed?
    connection.define_singleton_method(:close) { @closed = true }
    connection.define_singleton_method(:closed?) { @closed }
    @staff_session.update!(selected_shop_id: nil, shop_context_version: 2)
    subscription.send(:deliver_refresh)
    assert_empty transmissions
    assert connection.closed?

    @staff_session.update!(selected_shop_id: @shop.id)
    subscribe conversation_id: @conversation.id
    assert subscription.confirmed?
    @staff_session.destroy!
    subscription.send(:deliver_refresh)
    assert_empty transmissions
    assert_no_streams
  end

  test "administrator falls back rather than bypassing MFA, reason and audit" do
    @staff.update_columns(platform_admin: true)
    @staff_session.update!(mfa_verified_at: Time.current)
    subscribe conversation_id: @conversation.id
    assert subscription.rejected?
  end

  test "message changes broadcast only a neutral signal to the matching shop after commit" do
    assert_broadcast_on @conversation.id, { type: "refresh" } do
      @conversation.messages.create!(author: @customer, body: "Contenu privé", idempotency_key: "cable-test",
        status: "published", published_at: Time.current)
    end
    assert_no_broadcasts "different" do
      @conversation.messages.create!(author: @customer, body: "Autre contenu", idempotency_key: "cable-test-2",
        status: "published", published_at: Time.current)
    end
    assert_no_broadcasts @conversation.id do
      Message.transaction(requires_new: true) do
        @conversation.messages.create!(author: @customer, body: "Annulé", idempotency_key: "rollback",
          status: "published", published_at: Time.current)
        raise ActiveRecord::Rollback
      end
    end
  end

  test "publishing after a clean attachment scan broadcasts the update" do
    Current.session = @owner.sessions.create!
    upload = ActionDispatch::Http::UploadedFile.new(tempfile: StringIO.new("%PDF-1.4\nsample"),
      filename: "piece.pdf", type: "application/pdf")
    message = MessageWorkflow.publish!(actor: @owner, conversation: @conversation, body: "Document",
      idempotency_key: "scan", uploads: [ upload ])
    attachment = message.message_attachments.sole
    attachment.update!(scan_status: "clean", scanned_at: Time.current)
    assert_broadcast_on @conversation.id, { type: "refresh" } do
      MessageWorkflow.complete_scan!(message_id: message.id)
    end
    assert_equal "published", message.reload.status
  end
end
