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
    assert_not_includes response.body, "Admin reconciliation announcement"
    assert_includes response.body, "SMTPTimeout"
    assert_not_includes response.body, @recipient_user.email_address
    assert_select "input[type=checkbox][name='non_delivery_confirmed']"
    assert PlatformAdminAccessLog.exists?(actor: @admin, subject_type: "CommunicationRecipient",
      subject_id: @recipient.id.to_s, reason: "Inspect SMTP queue 123")
  end

  test "queue denies sessions without MFA and users without platform admin access" do
    sign_in_as(@admin)
    Current.session.update!(mfa_verified_at: nil)
    get admin_communication_deliveries_path
    assert_redirected_to new_session_path
    assert_empty PlatformAdminAccessLog.where(subject_type: "CommunicationRecipient",
      subject_id: @recipient.id.to_s)

    Current.reset
    sign_in_as(@seller)
    Current.session.update!(mfa_verified_at: Time.current)
    get admin_communication_deliveries_path
    assert_response :forbidden
    assert_empty PlatformAdminAccessLog.where(subject_type: "CommunicationRecipient",
      subject_id: @recipient.id.to_s)
  end

  test "only an explicit audited non-delivery decision enqueues a replay" do
    sign_in_as(@admin)
    Current.session.update!(mfa_verified_at: Time.current)
    post access_admin_communication_deliveries_path, params: { access_reason: "Incident 456" }

    assert_enqueued_with(job: CommunicationDeliveryJob, args: [ @recipient.id ]) do
      post reconcile_admin_communication_delivery_path(@recipient), params: {
        attempt: "1",
        action_kind: "replay_confirmed_not_delivered", reason: "SMTP dashboard confirms no acceptance",
        non_delivery_confirmed: "1"
      }
    end
    assert_redirected_to admin_communication_deliveries_path
    assert_equal "pending", @recipient.reload.status
    assert_equal "replay_confirmed_not_delivered", CommunicationDeliveryReconciliationEvent.sole.action
    assert PlatformAdminAccessLog.exists?(actor: @admin, subject_type: "CommunicationRecipient",
      subject_id: @recipient.id.to_s, reason: "Incident 456")
  end

  test "replay is rejected without the explicit non-delivery attestation" do
    sign_in_as(@admin)
    Current.session.update!(mfa_verified_at: Time.current)
    post access_admin_communication_deliveries_path, params: { access_reason: "Incident 789" }

    assert_no_enqueued_jobs only: CommunicationDeliveryJob do
      post reconcile_admin_communication_delivery_path(@recipient), params: {
        attempt: "1",
        action_kind: "replay_confirmed_not_delivered", reason: "SMTP status uncertain"
      }
    end
    assert_redirected_to admin_communication_deliveries_path
    assert_equal "unknown", @recipient.reload.status
    assert_empty CommunicationDeliveryReconciliationEvent.all
    assert_empty PlatformAdminAccessLog.where(actor: @admin, subject_type: "CommunicationRecipient",
      subject_id: @recipient.id.to_s)
  end

  test "an access grant cannot authorize a replay after MFA is revoked" do
    sign_in_as(@admin)
    Current.session.update!(mfa_verified_at: Time.current)
    post access_admin_communication_deliveries_path, params: { access_reason: "Incident MFA revoked" }
    @admin.sessions.update_all(mfa_verified_at: nil)

    assert_no_enqueued_jobs only: CommunicationDeliveryJob do
      assert_no_difference "CommunicationDeliveryReconciliationEvent.count" do
        post reconcile_admin_communication_delivery_path(@recipient), params: {
          action_kind: "replay_confirmed_not_delivered", reason: "Confirmed non-delivery",
          non_delivery_confirmed: "1"
        }
      end
    end
    assert_redirected_to new_session_path
    assert_equal "unknown", @recipient.reload.status
    assert_empty PlatformAdminAccessLog.where(subject_type: "CommunicationRecipient",
      subject_id: @recipient.id.to_s)
  end

  test "notification family reuses motivated access and rejects stale or unattested replays" do
    event = ServiceNotificationEvent.record_account!(user: @recipient_user, kind: "password_changed",
      event_key: "reconciliation-test")
    event.update!(email_status: "unknown", email_attempts: 2)
    sign_in_as(@admin)
    Current.session.update!(mfa_verified_at: Time.current)
    post access_admin_communication_deliveries_path(family: "service"), params: { access_reason: "Incident 238" }
    get admin_communication_deliveries_path(family: "service")
    assert_response :success
    assert_select "input[name=attempt][value='2']"
    assert_not_includes response.body, @recipient_user.email_address
    assert PlatformAdminAccessLog.exists?(actor: @admin, subject_type: "ServiceNotificationEvent", subject_id: event.id.to_s)

    path = reconcile_admin_communication_delivery_path(event, family: "service")
    decision = { reason: "Incident 238", action_kind: "replay_confirmed_not_delivered" }
    assert_no_enqueued_jobs(only: ServiceNotificationEmailJob) do
      post path, params: decision.merge(attempt: "1", non_delivery_confirmed: "1")
      post path, params: decision.merge(attempt: "2")
    end
    assert_equal "unknown", event.reload.email_status
    assert_enqueued_with(job: ServiceNotificationEmailJob, args: [ event.id ]) do
      post path, params: decision.merge(attempt: "2", non_delivery_confirmed: "1")
    end
    assert_equal "pending", event.reload.email_status
    audit = NotificationEmailReconciliationEvent.find_by!(service_notification_event: event)
    assert_equal [ @admin, 2, "unknown", "pending" ], [ audit.actor, audit.attempt, audit.previous_status, audit.resulting_status ]
  end

  test "service reconciliation queue keeps SQL bounded and audits every viewed row" do
    event = ServiceNotificationEvent.record_account!(user: @recipient_user,
      kind: "password_changed", event_key: "queue-load:0")
    event.update!(email_status: "unknown", email_attempts: 1, last_error_code: "SMTPTimeout")
    sign_in_as(@admin)
    Current.session.update!(mfa_verified_at: Time.current)
    post access_admin_communication_deliveries_path(family: "service"), params: { access_reason: "Queue load" }

    before_audit = PlatformAdminAccessLog.where(actor: @admin, subject_type: "ServiceNotificationEvent").count
    one_record_queries = count_service_queue_queries
    assert_select "article", count: 1
    small_view_audits = PlatformAdminAccessLog.where(actor: @admin, subject_type: "ServiceNotificationEvent").count - before_audit

    19.times do |index|
      event = ServiceNotificationEvent.record_account!(user: @recipient_user,
        kind: "password_changed", event_key: "queue-load:#{index + 1}")
      event.update!(email_status: "unknown", email_attempts: 1, last_error_code: "SMTPTimeout")
    end
    before_large_audit = PlatformAdminAccessLog.where(actor: @admin, subject_type: "ServiceNotificationEvent").count
    twenty_record_queries = count_service_queue_queries
    assert_select "article", count: 20
    large_view_audits = PlatformAdminAccessLog.where(actor: @admin, subject_type: "ServiceNotificationEvent").count - before_large_audit

    assert_equal 1, small_view_audits
    assert_equal 20, large_view_audits
    assert_equal one_record_queries, twenty_record_queries
  end

  private
    def count_service_queue_queries
      count = 0
      subscriber = lambda do |_name, _start, _finish, _id, payload|
        count += 1 unless payload[:cached] || %w[SCHEMA TRANSACTION].include?(payload[:name])
      end
      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
        get admin_communication_deliveries_path(family: "service")
      end
      assert_response :success
      count
    end
end
