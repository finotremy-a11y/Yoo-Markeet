require "test_helper"

class CommunicationDeliveryReconciliationTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper
  include ActionMailer::TestHelper

  setup do
    @seller = User.create!(email_address: "reconciliation-seller@example.com", password: "password",
      email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Reconciliation shop")
    @recipient_user = User.create!(email_address: "reconciliation-recipient@example.com", password: "password",
      email_verified_at: Time.current)
    @admin = users(:two)
    @admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Key")
    MfaRecoveryCode.generate_for!(user: @admin)
    PlatformAdminPromotion.call(user: @admin)
    @admin_session = @admin.sessions.create!(mfa_verified_at: Time.current)
    Current.session = @admin_session
    @seller_session = @seller.sessions.create!
    Current.session = @seller_session
    ActsAsTenant.with_tenant(@shop) do
      group = Group.create!(shop: @shop, name: "Reconciliation group")
      group.group_memberships.create!(shop: @shop, user: @recipient_user, role: "primary",
        status: "active", joined_at: Time.current)
      group.update!(status: "active")
    end
    Current.session = @recipient_user.sessions.create!
    NotificationPreferences.update!(actor: @recipient_user, category: "group_announcements", channel: "email", enabled: true)
    Current.session = @seller_session
    ActsAsTenant.current_tenant = @shop
    group = Group.find_by!(shop: @shop)
    communication = CommunicationWorkflow.create!(actor: @seller, scope_kind: "shop",
      category: "group_announcements", target_kind: "groups", target_ids: [ group.id ],
      subject: "Reconciliation announcement", body: "Synthetic body", idempotency_key: SecureRandom.uuid)
    preview = CommunicationWorkflow.preview!(actor: @seller, communication:)
    CommunicationWorkflow.confirm!(actor: @seller, communication:, token: preview.fetch(:token))
    @recipient = communication.reload.communication_recipients.find_by!(user: @recipient_user, channel: "email")
    @recipient.update!(status: "unknown", attempts: 1, last_error_code: "SMTPTimeout")
    Current.session = @admin_session
  end

  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "confirmed delivery closes an uncertain result once with an immutable audit record" do
    assert_no_enqueued_jobs only: CommunicationDeliveryJob do
      event = CommunicationDeliveryReconciliation.call(actor: @admin, recipient: @recipient,
        action: "confirm_delivered", reason: "SMTP provider confirms acceptance", access_reason: "Support case 123")

      assert_equal "confirm_delivered", event.action
      assert_equal "unknown", event.previous_status
      assert_equal "sent", event.resulting_status
      assert_equal "sent", @recipient.reload.status
      assert @recipient.delivered_at
      assert_equal @shop.id, event.shop_id
      assert_equal @admin, event.actor
      assert_equal 1, PlatformAdminAccessLog.where(subject_type: "CommunicationRecipient",
        subject_id: @recipient.id.to_s).count
      assert_not event.update(reason: "rewritten audit")
      assert_not event.destroy

      assert_raises(CommunicationDeliveryReconciliation::InvalidAction) do
        CommunicationDeliveryReconciliation.call(actor: @admin, recipient: @recipient,
          action: "replay_confirmed_not_delivered", reason: "Contradictory status",
          access_reason: "Support case 123")
      end
    end
    assert_equal 1, CommunicationDeliveryReconciliationEvent.count
  end

  test "a replay is queued only after an operator confirms external non-delivery" do
    assert_enqueued_with(job: CommunicationDeliveryJob, args: [ @recipient.id ]) do
      event = CommunicationDeliveryReconciliation.call(actor: @admin, recipient: @recipient,
        action: "replay_confirmed_not_delivered", reason: "SMTP provider confirms no acceptance",
        access_reason: "Support case 456", non_delivery_confirmed: true)
      assert_equal "pending", event.resulting_status
    end
    assert_equal "pending", @recipient.reload.status
    assert_nil @recipient.delivered_at
    assert_equal "OperatorConfirmedNonDelivery", @recipient.last_error_code
    assert_equal 1, CommunicationDeliveryReconciliationEvent.count
    assert_raises(CommunicationDeliveryReconciliation::InvalidAction) do
      CommunicationDeliveryReconciliation.call(actor: @admin, recipient: @recipient,
        action: "replay_confirmed_not_delivered", reason: "Second replay",
        access_reason: "Support case 456", non_delivery_confirmed: true)
    end
    assert_equal 1, CommunicationDeliveryReconciliationEvent.count
  end

  test "a replay cannot be queued without explicit non-delivery attestation" do
    assert_no_enqueued_jobs only: CommunicationDeliveryJob do
      assert_raises(CommunicationDeliveryReconciliation::InvalidAction) do
        CommunicationDeliveryReconciliation.call(actor: @admin, recipient: @recipient,
          action: "replay_confirmed_not_delivered", reason: "SMTP status uncertain",
          access_reason: "Support case 789")
      end
    end
    assert_equal "unknown", @recipient.reload.status
    assert_empty CommunicationDeliveryReconciliationEvent.all
  end

  test "dispatcher recovers a lost attested replay without resending uncertain or completed emails" do
    assert_no_enqueued_jobs only: CommunicationDeliveryJob do
      CommunicationDeliveryDispatchJob.perform_now
    end
    assert_equal "unknown", @recipient.reload.status

    CommunicationDeliveryReconciliation.call(actor: @admin, recipient: @recipient,
      action: "replay_confirmed_not_delivered", reason: "SMTP archive confirms non-delivery",
      access_reason: "Recovery case", non_delivery_confirmed: true)
    clear_enqueued_jobs

    assert_enqueued_with(job: CommunicationDeliveryJob, args: [ @recipient.id ]) do
      CommunicationDeliveryDispatchJob.perform_now
    end
    assert_emails 1 do
      CommunicationDeliveryJob.perform_now(@recipient.id)
      CommunicationDeliveryJob.perform_now(@recipient.id)
    end
    assert_equal "sent", @recipient.reload.status
    assert_equal 2, @recipient.attempts
    assert_equal 1, CommunicationDeliveryReconciliationEvent.count
    assert_no_enqueued_jobs only: CommunicationDeliveryJob do
      CommunicationDeliveryDispatchJob.perform_now
    end
  end

  test "an attested replay still rechecks recipient preferences before sending" do
    CommunicationDeliveryReconciliation.call(actor: @admin, recipient: @recipient,
      action: "replay_confirmed_not_delivered", reason: "SMTP archive confirms non-delivery",
      access_reason: "Withdrawal case", non_delivery_confirmed: true)
    Current.session = @recipient_user.sessions.create!
    NotificationPreferences.update!(actor: @recipient_user, category: "group_announcements",
      channel: "email", enabled: false)

    assert_no_emails { CommunicationDeliveryJob.perform_now(@recipient.id) }
    assert_equal "suppressed", @recipient.reload.status
    assert_equal "preference_disabled", @recipient.suppression_reason
    assert_equal 1, CommunicationDeliveryReconciliationEvent.count
  end

  test "unverified admin session invalid action blank reasons and exhausted attempts are rejected" do
    Current.session = @seller_session
    assert_raises(Pundit::NotAuthorizedError) do
      CommunicationDeliveryReconciliation.call(actor: @seller, recipient: @recipient,
        action: "confirm_delivered", reason: "Confirmed", access_reason: "Case")
    end
    Current.session = @admin.sessions.create!
    assert_raises(Pundit::NotAuthorizedError) do
      CommunicationDeliveryReconciliation.call(actor: @admin, recipient: @recipient,
        action: "confirm_delivered", reason: "Confirmed", access_reason: "Case")
    end
    Current.session = @admin.sessions.create!(mfa_verified_at: Time.current)
    assert_raises(CommunicationDeliveryReconciliation::InvalidAction) do
      CommunicationDeliveryReconciliation.call(actor: @admin, recipient: @recipient,
        action: "confirm_delivered", reason: " ", access_reason: "Case")
    end
    @recipient.update!(attempts: 5)
    assert_raises(CommunicationDeliveryReconciliation::InvalidAction) do
      CommunicationDeliveryReconciliation.call(actor: @admin, recipient: @recipient,
        action: "replay_confirmed_not_delivered", reason: "Confirmed no delivery",
        access_reason: "Case", non_delivery_confirmed: true)
    end
    assert_equal "unknown", @recipient.reload.status
    assert_empty CommunicationDeliveryReconciliationEvent.all
    CommunicationDeliveryReconciliation.call(actor: @admin, recipient: @recipient,
      action: "confirm_delivered", reason: "SMTP archive confirms acceptance",
      access_reason: "Case")
    assert_equal "sent", @recipient.reload.status
    assert_equal 1, CommunicationDeliveryReconciliationEvent.count
  end
end
