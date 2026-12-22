require "test_helper"

class BillingIncidentNotificationTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  setup do
    skip "Requires a disposable isolated test database" unless ENV["BILLING_ISOLATED_TEST"] == "1"

    @previous_billing_enabled = Rails.configuration.x.billing_enabled
    Rails.configuration.x.billing_enabled = true
    @owner = create_seller
    application = SellerApplication.create!(user: @owner, status: "accepted")
    @shop = Shop.create!(user: @owner, seller_application: application, name: "Synthetic alert shop")
    @issuer = ActsAsTenant.with_tenant(@shop) do
      issuer = BillingIssuer.create!(shop: @shop, legal_reference: SecureRandom.uuid, legal_identity: { "name" => "Synthetic issuer" })
      BillingIssuerShop.create!(shop: @shop, billing_issuer: issuer)
      issuer
    end
    @incident = ActsAsTenant.with_tenant(@shop) { BillingIncident.record_issuer!(shop: @shop, issuer_id: @issuer.id) }
    @event = ServiceNotificationEvent.find_by!(billing_incident_id: @incident.id, user: @owner)
    @notice = PersonalNotification.find_by!(service_notification_event: @event)
  end

  teardown do
    Rails.configuration.x.billing_enabled = @previous_billing_enabled unless @previous_billing_enabled.nil?
    Current.reset
  end

  test "notification reading is independent and ownership transfer revokes old access" do
    sign_in_as(@owner)
    get personal_notifications_path
    assert_response :success
    assert_includes response.body, I18n.t("personal_notifications.billing_incidents.accounting_closure_unknown")
    assert_includes response.body, "Synthetic alert shop"
    patch personal_notification_path(@notice)
    assert_redirected_to personal_notifications_path
    assert @notice.reload.read_at?
    assert_nil ActsAsTenant.with_tenant(@shop) { @incident.reload.resolved_at }

    new_owner = create_seller
    assert_enqueued_with(job: BillingIncidentOwnerProjectionJob, args: [ @shop.id ]) { @shop.update!(user: new_owner) }
    BillingIncidentOwnerProjectionJob.perform_now(@shop.id)
    new_notice = PersonalNotification.find_by!(user: new_owner, service_notification_event_id:
      ServiceNotificationEvent.find_by!(billing_incident_id: @incident.id, user: new_owner).id)
    get personal_notifications_path
    assert_response :success
    assert_not_includes response.body, "Synthetic alert shop"
    patch personal_notification_path(@notice)
    assert_response :not_found

    sign_in_as(new_owner)
    get personal_notifications_path
    assert_response :success
    assert_includes response.body, "Synthetic alert shop"
    assert_includes response.body, I18n.t("personal_notifications.incident_open")
    assert_not new_notice.read_at?
    assert_nil ActsAsTenant.with_tenant(@shop) { @incident.reload.resolved_at }
  end

  test "open incident identity is unique in the database" do
    assert_raises(ActiveRecord::RecordNotUnique) do
      ActsAsTenant.with_tenant(@shop) do
        BillingIncident.insert_all!([ { shop_id: @shop.id, billing_issuer_id: @issuer.id,
          kind: "accounting_closure_unknown", opened_at: Time.current } ])
      end
    end
    assert_equal 1, ActsAsTenant.with_tenant(@shop) { BillingIncident.open.where(billing_issuer_id: @issuer.id).count }
  end

  test "existing account notifications remain readable with billing incidents" do
    event = ServiceNotificationEvent.record_account!(user: @owner, kind: "email_change_requested",
      event_key: "billing-incident-account:#{SecureRandom.uuid}")
    notice = PersonalNotification.find_by!(service_notification_event: event)
    sign_in_as(@owner)
    get personal_notifications_path
    assert_response :success
    assert_select "h2", I18n.t("personal_notifications.events.email_change_requested")
    patch personal_notification_path(notice)
    assert_redirected_to personal_notifications_path
    assert notice.reload.read_at?
  end

  test "a suspended owner cannot see or read billing incident notifications" do
    @owner.update!(moderation_suspended_at: Time.current)
    assert_not PersonalNotificationPolicy::Scope.new(@owner, PersonalNotification).resolve.exists?(id: @notice.id)
    assert_not ActsAsTenant.without_tenant { PersonalNotificationPolicy.new(@owner, @notice).update? }
    assert_nil @notice.reload.read_at
  end

  test "a different shop cannot see or read the incident notification" do
    other_owner = create_seller
    application = SellerApplication.create!(user: other_owner, status: "accepted")
    other_shop = Shop.create!(user: other_owner, seller_application: application, name: "Synthetic other shop")
    sign_in_as(other_owner)
    get personal_notifications_path
    assert_response :success
    assert_not_includes response.body, "Synthetic alert shop"
    patch personal_notification_path(@notice)
    assert_response :not_found
    assert_nil @notice.reload.read_at

    assert_raises(ActiveRecord::InvalidForeignKey) do
      ActsAsTenant.with_tenant(other_shop) do
        BillingIncident.insert_all!([ { shop_id: other_shop.id, billing_issuer_id: @issuer.id,
          kind: "accounting_closure_unknown", opened_at: Time.current } ])
      end
    end
  end

  private
    def create_seller
      User.create!(email_address: "incident-owner-#{SecureRandom.hex(6)}@example.test",
        password: "password", email_verified_at: Time.current, seller: true)
    end
end
