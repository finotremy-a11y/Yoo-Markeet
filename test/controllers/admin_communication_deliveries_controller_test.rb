require "test_helper"

class AdminCommunicationDeliveriesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @seller = User.create!(email_address: "delivery-admin-seller@example.com", password: "password",
      email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Delivery admin shop")
    @recipient_user = User.create!(email_address: "delivery-admin-recipient@example.com", password: "password",
      email_verified_at: Time.current)
    ActsAsTenant.with_tenant(@shop) do
      @group = Group.create!(shop: @shop, name: "Delivery admin group")
      @group.group_memberships.create!(shop: @shop, user: @recipient_user, role: "primary",
        status: "active", joined_at: Time.current)
      @group.update!(status: "active")
    end
    @admin = users(:two)
    @admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Key")
    MfaRecoveryCode.generate_for!(user: @admin)
    PlatformAdminPromotion.call(user: @admin)
    sign_in_as(@admin)
    Current.session.update!(mfa_verified_at: Time.current)
    Current.reset
    sign_in_as(@seller)
    Current.session = @recipient_user.sessions.create!
    NotificationPreferences.update!(actor: @recipient_user, category: "group_announcements", channel: "email", enabled: true)
    Current.reset
    sign_in_as(@seller)
    Current.session = @seller.sessions.create!
    ActsAsTenant.with_tenant(@shop) do
      communication = CommunicationWorkflow.create!(actor: @seller, scope_kind: "shop",
        category: "group_announcements", target_kind: "groups", target_ids: [ @group.id ],
        subject: "Admin reconciliation announcement", body: "Synthetic body", idempotency_key: SecureRandom.uuid)
      preview = CommunicationWorkflow.preview!(actor: @seller, communication:)
      CommunicationWorkflow.confirm!(actor: @seller, communication:, token: preview.fetch(:token))
      @recipient = communication.reload.communication_recipients.find_by!(user: @recipient_user, channel: "email")
      @recipient.update!(status: "unknown", attempts: 1, last_error_code: "SMTPTimeout")
    end
    Current.reset
  end

  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "queue requires platform MFA and motivated access and hides recipient addresses" do
    sign_in_as(@admin)
    Current.session.update!(mfa_verified_at: Time.current)
    get admin_communication_deliveries_path
    assert_response :success
    assert_not_includes response.body, "Admin reconciliation announcement"
    assert_no_difference "PlatformAdminAccessLog.count" do
      post access_admin_communication_deliveries_path, params: { access_reason: " " }
    end
    assert_redirected_to admin_communication_deliveries_path

    post access_admin_communication_deliveries_path, params: { access_reason: "Inspect SMTP queue 123" }
    get admin_communication_deliveries_path
    assert_response :success
    assert_includes response.body, "Admin reconciliation announcement"
    assert_not_includes response.body, @recipient_user.email_address
    assert PlatformAdminAccessLog.exists?(actor: @admin, subject_type: "CommunicationRecipient",
      subject_id: @recipient.id.to_s, reason: "Inspect SMTP queue 123")
  end

  test "only an explicit audited non-delivery decision enqueues a replay" do
    sign_in_as(@admin)
    Current.session.update!(mfa_verified_at: Time.current)
    post access_admin_communication_deliveries_path, params: { access_reason: "Incident 456" }

    assert_enqueued_with(job: CommunicationDeliveryJob, args: [ @recipient.id ]) do
      post reconcile_admin_communication_delivery_path(@recipient), params: {
        action_kind: "replay_confirmed_not_delivered", reason: "SMTP dashboard confirms no acceptance"
      }
    end
    assert_redirected_to admin_communication_deliveries_path
    assert_equal "pending", @recipient.reload.status
    assert_equal "replay_confirmed_not_delivered", CommunicationDeliveryReconciliationEvent.sole.action
    assert PlatformAdminAccessLog.exists?(actor: @admin, subject_type: "CommunicationRecipient",
      subject_id: @recipient.id.to_s, reason: "Incident 456")
  end
end
