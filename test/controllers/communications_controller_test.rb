require "test_helper"

class CommunicationsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @seller = User.create!(email_address: "broadcast-http-seller@example.com", password: "password",
      email_verified_at: Time.current, seller: true)
    @member = User.create!(email_address: "broadcast-http-member@example.com", password: "password",
      email_verified_at: Time.current)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @shop = Shop.create!(user: @seller, seller_application: application, name: "HTTP broadcasts")
    ActsAsTenant.with_tenant(@shop) do
      @group = Group.create!(shop: @shop, name: "HTTP group")
      @group.group_memberships.create!(shop: @shop, user: @member, role: "primary",
        status: "active", joined_at: Time.current)
      @group.update!(status: "active")
    end
    ActsAsTenant.current_tenant = nil
    sign_in_as(@seller)
  end

  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "default off group announcement crosses the HTTP boundary without an ambient tenant" do
    communication = confirm_over_http
    assert_empty communication.communication_recipients
    conversation = Conversation.find_by!(group_id: @group.id)
    assert_equal communication.body, conversation.messages.sole.body
    assert_empty MessageNotification.where(message_id: conversation.messages.select(:id))

    sign_in_as(@member)
    assert_nil ActsAsTenant.current_tenant
    get conversation_path(conversation)
    assert_response :success
    assert_includes response.body, communication.body
    assert_nil ActsAsTenant.current_tenant
  end

  test "opted in group recipients and their membership context are confirmed without an ambient tenant" do
    enable_member_app_alerts("group_announcements")
    communication = confirm_over_http
    recipient = communication.communication_recipients.sole
    assert_equal @member.id, recipient.user_id
    assert_equal [ @group.id ], recipient.communication_recipient_groups.pluck(:group_id)
  end

  test "shop follower targets can be created previewed and confirmed without an ambient tenant" do
    ActsAsTenant.with_tenant(@shop) { ShopFollow.create!(shop: @shop, user: @member) }
    enable_member_app_alerts("shop_news")
    communication = confirm_over_http(category: "shop_news", target_kind: "shop_followers", target_ids: [])
    assert_equal @member.id, communication.communication_recipients.sole.user_id
    assert_nil Conversation.find_by(group_id: @group.id)
  end

  test "platform targets can be created previewed and confirmed without an ambient tenant" do
    enable_member_app_alerts("shop_news")
    admin = users(:two)
    admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Key")
    MfaRecoveryCode.generate_for!(user: admin)
    PlatformAdminPromotion.call(user: admin)
    sign_in_as(admin)
    Current.session.update!(mfa_verified_at: Time.current)

    communication = confirm_over_http(scope_kind: "platform", category: "shop_news",
      target_kind: "platform_users", target_ids: [ @member.id ])
    assert_nil communication.shop_id
    assert_equal @member.id, communication.communication_recipients.sole.user_id
  end

  test "platform shop audience filter confirms the exact current shop-linked accounts" do
    unrelated = User.create!(email_address: "broadcast-http-unrelated@example.com", password: "password",
      email_verified_at: Time.current)
    enable_app_alert(@seller)
    enable_app_alert(@member)
    admin = users(:two)
    admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Key")
    MfaRecoveryCode.generate_for!(user: admin)
    PlatformAdminPromotion.call(user: admin)
    sign_in_as(admin)
    Current.session.update!(mfa_verified_at: Time.current)

    communication = confirm_over_http(scope_kind: "platform", category: "shop_news",
      target_kind: "platform_shop_accounts", target_shop_id: @shop.id, target_ids: [])

    assert_equal [ @member.id, @seller.id ].sort, communication.communication_targets.pluck(:user_id).sort
    assert_equal [ @member.id, @seller.id ].sort, communication.communication_recipients.pluck(:user_id).uniq.sort
    assert_not_includes communication.communication_targets.pluck(:user_id), unrelated.id
    assert_equal @shop.id, communication.target_shop_id
  end

  private
    def enable_app_alert(user)
      previous = Current.session
      Current.session = user.sessions.create!
      NotificationPreferences.update!(actor: user, category: "shop_news", channel: "app", enabled: true)
    ensure
      Current.session = previous
    end

    def enable_member_app_alerts(category)
      sign_in_as(@member)
      NotificationPreferences.update!(actor: @member, category:, channel: "app", enabled: true)
      sign_in_as(@seller)
    end

    def confirm_over_http(**overrides)
      attributes = { scope_kind: "shop", category: "group_announcements", target_kind: "groups",
        target_ids: [ @group.id ], subject: "HTTP announcement", body: "Visible without optional alerts",
        idempotency_key: SecureRandom.uuid }.merge(overrides)
      assert_nil ActsAsTenant.current_tenant
      post communications_path, params: { communication: attributes }
      communication = Communication.find_by!(idempotency_key: attributes.fetch(:idempotency_key))
      assert_redirected_to edit_communication_path(communication)
      assert_nil ActsAsTenant.current_tenant
      get edit_communication_path(communication)
      assert_response :success
      get preview_communication_path(communication)
      assert_response :success
      assert_nil ActsAsTenant.current_tenant
      token = css_select("input[name=token]").sole["value"]
      post confirm_communication_path(communication), params: { token: }
      assert_redirected_to communication_path(communication)
      assert_nil ActsAsTenant.current_tenant
      get communication_path(communication)
      assert_response :success
      assert_nil ActsAsTenant.current_tenant
      communication.reload
    end
end
