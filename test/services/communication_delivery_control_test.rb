require "test_helper"

class CommunicationDeliveryControlTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    @owner = user("pause-owner")
    @owner.update!(seller: true)
    application = SellerApplication.create!(user: @owner, status: "accepted")
    @shop = Shop.create!(user: @owner, seller_application: application, name: "Pause")
    @author = user("pause-author")
    @recipient_user = user("pause-recipient")
    @owner_session = @owner.sessions.create!
    @recipient_session = @recipient_user.sessions.create!
    ActsAsTenant.current_tenant = @shop
    @membership = ShopStaffMembership.create!(shop: @shop, user: @author, accepted_at: Time.current)
    @membership.permissions.create!(shop: @shop, permission: "communications", granted_by: @owner, granted_at: Time.current)
    ShopFollow.create!(shop: @shop, user: @recipient_user)
    Current.session = @recipient_session
    preference = NotificationPreferences.update!(actor: @recipient_user, category: "shop_news", channel: "app", enabled: true)
    @communication = Communication.create!(scope_kind: "shop", shop: @shop, author: @author,
      category: "shop_news", target_kind: "shop_followers", subject: "News", body: "Body",
      idempotency_key: SecureRandom.uuid)
    @communication.update!(status: "confirmed", confirmed_at: Time.current, confirmed_revision: @communication.revision,
      confirmed_recipients_digest: "a" * 64)
    @recipient = @communication.communication_recipients.create!(shop_id: @shop.id, user: @recipient_user,
      channel: "app", confirmed_revision: @communication.revision, confirmed_preference_revision: preference.revision)
    Current.session = @owner_session
  end

  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "withdrawal pauses without changing the frozen recipients and regrant never resumes automatically" do
    ids = @communication.communication_recipients.pluck(:id)
    workflow.update_permissions!(@membership.id, [])
    pause = CommunicationDeliveryPause.open.find_by!(communication: @communication)
    assert_equal "permission_withdrawn", pause.reason
    assert_equal @owner.id, pause.paused_by_id
    CommunicationDeliveryJob.perform_now(@recipient.id)
    assert_equal "pending", @recipient.reload.status
    assert_equal ids, @communication.communication_recipients.pluck(:id)
    assert_raises(Pundit::NotAuthorizedError) { CommunicationDeliveryControl.resume!(actor: @owner, pause:) }

    workflow.update_permissions!(@membership.id, %w[communications])
    CommunicationDeliveryJob.perform_now(@recipient.id)
    assert_equal "pending", @recipient.reload.status
    assert_nil pause.reload.resumed_at

    CommunicationDeliveryControl.resume!(actor: @owner, pause:)
    assert_equal @owner.id, pause.reload.resumed_by_id
    CommunicationDeliveryJob.perform_now(@recipient.id)
    assert_equal "sent", @recipient.reload.status
    assert_equal ids, @communication.communication_recipients.pluck(:id)
  end

  test "withdrawn preference is rechecked after explicit resume without adding recipients" do
    workflow.update_permissions!(@membership.id, [])
    pause = CommunicationDeliveryPause.open.find_by!(communication: @communication)
    Current.session = @recipient_session
    NotificationPreferences.update!(actor: @recipient_user, category: "shop_news", channel: "app", enabled: false)
    Current.session = @owner_session
    workflow.update_permissions!(@membership.id, %w[communications])
    CommunicationDeliveryControl.resume!(actor: @owner, pause:)
    CommunicationDeliveryJob.perform_now(@recipient.id)

    assert_equal "suppressed", @recipient.reload.status
    assert_equal "preference_disabled", @recipient.suppression_reason
    assert_equal [ @recipient.id ], @communication.communication_recipients.pluck(:id)
  end

  test "closing the author account preserves the campaign in pause" do
    assert_equal :closed, AccountClosure.call(user: @author, password: "password")
    pause = CommunicationDeliveryPause.open.find_by!(communication: @communication)
    assert_equal "account_closed", pause.reason
    CommunicationDeliveryJob.perform_now(@recipient.id)
    assert_equal "pending", @recipient.reload.status
    assert_raises(Pundit::NotAuthorizedError) { CommunicationDeliveryControl.resume!(actor: @owner, pause:) }
  end

  test "suspension pauses authored campaigns without suppressing their undelivered recipients" do
    admin = user("pause-moderator")
    admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Key")
    MfaRecoveryCode.generate_for!(user: admin)
    PlatformAdminPromotion.call(user: admin)
    Current.session = admin.sessions.create!(mfa_verified_at: Time.current)
    CommunicationModeration.decide!(actor: admin, target: @author, action: "suspend_account",
      reason: "Test", access_reason: "Test")
    pause = CommunicationDeliveryPause.open.find_by!(communication: @communication)
    assert_equal "account_suspended", pause.reason
    assert_equal "pending", @recipient.reload.status

    CommunicationModeration.decide!(actor: admin, target: @author, action: "reactivate_account",
      reason: "Test", access_reason: "Test")
    CommunicationDeliveryJob.perform_now(@recipient.id)
    assert_equal "pending", @recipient.reload.status
    assert_nil pause.reload.resumed_at
  end

  test "uncertain delivery is not replayed by a resumption" do
    @recipient.update!(status: "unknown", last_error_code: "InterruptedDelivery")
    workflow.update_permissions!(@membership.id, [])
    pause = CommunicationDeliveryPause.open.find_by!(communication: @communication)
    workflow.update_permissions!(@membership.id, %w[communications])
    clear_enqueued_jobs
    assert_no_enqueued_jobs(only: CommunicationDeliveryJob) do
      CommunicationDeliveryControl.resume!(actor: @owner, pause:)
    end
    assert_equal "unknown", @recipient.reload.status
  end

  test "a queued email remains pending without consuming an attempt while paused" do
    Current.session = @recipient_session
    preference = NotificationPreferences.update!(actor: @recipient_user, category: "shop_news", channel: "email", enabled: true)
    email = @communication.communication_recipients.create!(shop_id: @shop.id, user: @recipient_user, channel: "email",
      confirmed_revision: @communication.revision, confirmed_preference_revision: preference.revision)
    Current.session = @owner_session
    workflow.update_permissions!(@membership.id, [])
    assert_no_difference "ActionMailer::Base.deliveries.size" do
      CommunicationDeliveryJob.perform_now(email.id)
    end
    assert_equal "pending", email.reload.status
    assert_equal 0, email.attempts
  end

  test "revocation after claiming an email but before delivery restores its pending state" do
    Current.session = @recipient_session
    preference = NotificationPreferences.update!(actor: @recipient_user, category: "shop_news", channel: "email", enabled: true)
    email = @communication.communication_recipients.create!(shop_id: @shop.id, user: @recipient_user, channel: "email",
      confirmed_revision: @communication.revision, confirmed_preference_revision: preference.revision)
    Current.session = @owner_session
    original = NotificationEmailAttempt.method(:claim)
    revoke = -> { workflow.update_permissions!(@membership.id, []) }
    begin
      NotificationEmailAttempt.define_singleton_method(:claim) do |record|
        attempt = original.call(record)
        revoke.call
        attempt
      end
      assert_no_difference "ActionMailer::Base.deliveries.size" do
        CommunicationDeliveryJob.perform_now(email.id)
      end
    ensure
      NotificationEmailAttempt.define_singleton_method(:claim, original)
    end
    assert_equal "pending", email.reload.status
    assert_equal 0, email.attempts
    assert CommunicationDeliveryPause.open.exists?(communication: @communication)
  end

  test "a delivery sent before revocation remains unchanged" do
    email = @communication.communication_recipients.create!(shop_id: @shop.id, user: @recipient_user, channel: "email",
      status: "sent", delivered_at: Time.current, confirmed_revision: @communication.revision)
    previous = email.attributes.slice("status", "delivered_at", "attempts")
    workflow.update_permissions!(@membership.id, [])
    assert_equal previous, email.reload.attributes.slice(*previous.keys)
    assert CommunicationDeliveryPause.open.exists?(communication: @communication)
  end

  test "pause history cannot be altered or destroyed after recording" do
    workflow.update_permissions!(@membership.id, [])
    pause = CommunicationDeliveryPause.open.find_by!(communication: @communication)
    assert_not pause.update(reason: "access_unavailable")
    assert_not pause.destroy
    pause.reload
    workflow.update_permissions!(@membership.id, %w[communications])
    CommunicationDeliveryControl.resume!(actor: @owner, pause:)
    pause.reload
    assert_not pause.update(resumed_at: 1.day.ago)
    assert_not pause.destroy
  end

  private
    def user(name)
      User.create!(email_address: "#{name}@example.com", password: "password", email_verified_at: Time.current)
    end

    def workflow
      ShopStaffWorkflow.new(actor: @owner, shop: @shop)
    end
end
