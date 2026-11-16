require "test_helper"

class ModerationNotificationJobTest < ActiveJob::TestCase
  include ActionMailer::TestHelper
  setup do
    @seller = users(:one)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @seller.update!(seller: true)
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Ferme")
    @admin = users(:two)
    @admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Clé")
    MfaRecoveryCode.generate_for!(user: @admin)
    PlatformAdminPromotion.call(user: @admin)
    @admin_session = @admin.sessions.create!(mfa_verified_at: Time.current)
    @seller_session = @seller.sessions.create!
    Current.session = @admin_session
    ActsAsTenant.with_tenant(@shop) do
      @product = Product.create!(name: "Pomme", published: true)
      @event = @product.moderate!(actor: @admin, measure: "suspended", category: "legal_or_platform_rules",
        reason: "Informations manquantes", corrections: "Compléter")
      Current.session = @seller_session
      @review = ProductModerationReviewWorkflow.submit!(product: @product, actor: @seller, statement: "Dossier corrigé")
    end
  end

  teardown { Current.reset }

  test "delivery is recorded and repeated jobs do not send duplicates" do
    assert_emails 1 do
      ModerationNotificationJob.perform_now("moderation", @shop.id, @event.id)
      ModerationNotificationJob.perform_now("moderation", @shop.id, @event.id)
    end
    ActsAsTenant.with_tenant(@shop) { assert @event.reload.notification_delivered_at }
    assert_emails 1 do
      ModerationNotificationJob.perform_now("receipt", @shop.id, @review.id)
      ModerationNotificationJob.perform_now("receipt", @shop.id, @review.id)
    end
    ActsAsTenant.with_tenant(@shop) do
      assert @review.reload.acknowledged_at
      Current.session = @admin_session
      ProductModerationReviewWorkflow.request_information!(review: @review, actor: @admin, message: "Fournir le détail")
      event = @review.events.find_by!(event_type: "information_requested")
      assert_emails 1 do
        ModerationNotificationJob.perform_now("review", @shop.id, event.id)
        ModerationNotificationJob.perform_now("review", @shop.id, event.id)
      end
      assert event.reload.notification_delivered_at
    end
  end

  test "dispatcher recovers notifications that were not enqueued" do
    assert_enqueued_jobs 2, only: ModerationNotificationJob do
      ModerationNotificationDispatchJob.perform_now
    end
    assert_enqueued_with(job: ModerationNotificationJob, args: [ "moderation", @shop.id, @event.id ])
    assert_enqueued_with(job: ModerationNotificationJob, args: [ "receipt", @shop.id, @review.id ])
  end

  test "failed delivery remains pending and is retried" do
    previous = ActionMailer::Base.perform_deliveries
    ActionMailer::Base.perform_deliveries = false
    assert_enqueued_with(job: ModerationNotificationJob, args: [ "moderation", @shop.id, @event.id ]) do
      ModerationNotificationJob.perform_now("moderation", @shop.id, @event.id)
    end
    ActsAsTenant.with_tenant(@shop) { assert_nil @event.reload.notification_delivered_at }
  ensure
    ActionMailer::Base.perform_deliveries = previous
  end
end
