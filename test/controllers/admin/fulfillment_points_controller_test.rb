require "test_helper"

class Admin::FulfillmentPointsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @admin = users(:one)
    @admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Points key")
    MfaRecoveryCode.generate_for!(user: @admin)
    PlatformAdminPromotion.call(user: @admin)
    @other = users(:two)
    @first = create_point("first", active: true)
    @second = create_point("second", active: false)
    sign_in_admin
  end

  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "a distinct reason is required before listing or opening a direct link" do
    post access_admin_orders_path, params: { access_reason: "Other consultation" }
    assert_no_difference "PlatformAdminAccessLog.count" do
      get admin_fulfillment_points_path
      assert_response :success
      assert_select "[data-admin-fulfillment-point]", count: 0
      get admin_fulfillment_point_path(@first)
      assert_redirected_to admin_fulfillment_points_path
    end
  end

  test "only an administrator with MFA can open the list and details" do
    sign_out
    get admin_fulfillment_points_path
    assert_redirected_to new_session_path
    sign_in_as(@other)
    Current.session.update!(mfa_verified_at: Time.current)
    assert_no_difference "PlatformAdminAccessLog.count" do
      get admin_fulfillment_points_path
      assert_response :forbidden
      get admin_fulfillment_point_path(@first)
      assert_response :forbidden
      post access_admin_fulfillment_points_path, params: { access_reason: "Synthetic consultation" }
      assert_response :forbidden
    end
    sign_in_admin
    grant_access
    Current.session.update!(mfa_verified_at: nil)
    get admin_fulfillment_points_path
    assert_redirected_to new_session_path
  end

  test "list and detail audit visible points and shops without exposing excluded fields" do
    grant_access
    ActsAsTenant.current_tenant = @first.shop
    before = ActsAsTenant.without_tenant { FulfillmentPoint.order(:id).map(&:attributes) }
    assert_no_enqueued_jobs do
      assert_no_difference "ActionMailer::Base.deliveries.size" do
        assert_difference "PlatformAdminAccessLog.count", 5 do
          get admin_fulfillment_points_path(status: "all")
        end
      end
    end
    assert_response :success
    assert_same @first.shop, ActsAsTenant.current_tenant
    assert_select "[data-admin-fulfillment-point]", count: 2
    assert_includes response.body, @first.shop.name
    assert_includes response.body, @second.shop.name
    assert_not_includes response.body, "Synthetic address"
    assert_not_includes response.body, "PRIVATE instructions"
    assert_equal before, ActsAsTenant.without_tenant { FulfillmentPoint.order(:id).map(&:attributes) }
    assert_difference "PlatformAdminAccessLog.count", 2 do
      get admin_fulfillment_point_path(@second)
    end
    assert_response :success
    assert_includes response.body, "Synthetic address second"
    assert_not_includes response.body, "PRIVATE instructions"
    assert_not_includes response.body, "Synthetic address first"
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_equal "no-referrer", response.headers["Referrer-Policy"]
    assert_select "meta[name=turbo-cache-control][content=no-cache]"
    assert_equal %w[FulfillmentPoint Shop], PlatformAdminAccessLog.order(:id).last(2).map(&:subject_type)
    assert_not_includes PlatformAdminAccessLog.order(:id).last(2).map(&:attributes).to_s, "Synthetic address"
  end

  test "filter and expiry do not disclose other points" do
    grant_access
    get admin_fulfillment_points_path(status: "active")
    assert_response :success
    assert_select "[data-admin-fulfillment-point]", count: 1
    assert_includes response.body, @first.name
    assert_not_includes response.body, @second.name
    get admin_fulfillment_points_path(status: "inactive")
    assert_includes response.body, @second.name
    assert_not_includes response.body, @first.name
    assert_no_difference "PlatformAdminAccessLog.count" do
      get admin_fulfillment_points_path(status: "invalid")
    end
    assert_response :bad_request
    travel 10.minutes do
      get admin_fulfillment_point_path(@first)
      assert_redirected_to admin_fulfillment_points_path
    end
    grant_access
    @admin.update!(platform_admin: false)
    get admin_fulfillment_point_path(@first)
    assert_response :forbidden
  end

  test "journal failure rolls back page and detail before disclosure" do
    grant_access
    original = PlatformAdminAccessLog.method(:record_access!)
    PlatformAdminAccessLog.define_singleton_method(:record_access!) do |**attributes|
      original.call(**attributes)
      raise ActiveRecord::StatementInvalid, "private audit failure"
    end

    [ admin_fulfillment_points_path, admin_fulfillment_point_path(@first) ].each do |path|
      assert_no_difference "PlatformAdminAccessLog.count" do
        get path
      end
      assert_response :service_unavailable
      assert_not_includes response.body, "private audit failure"
      assert_not_includes response.body, @first.name
    end
  ensure
    PlatformAdminAccessLog.define_singleton_method(:record_access!, original) if original
  end

  test "pagination only journals the points displayed on each page" do
    ActsAsTenant.with_tenant(@first.shop) do
      21.times do |index|
        FulfillmentPoint.create!(name: "Synthetic page #{index}", mode: "pickup", location: "Synthetic location")
      end
    end
    expected = ActsAsTenant.without_tenant { FulfillmentPoint.order(created_at: :desc, id: :desc).pluck(:id).map(&:to_s) }
    grant_access
    assert_difference "PlatformAdminAccessLog.count", 41 do
      get admin_fulfillment_points_path
    end
    assert_equal expected.first(20), css_select("[data-admin-fulfillment-point]").map { _1["data-admin-fulfillment-point"] }
    assert_difference "PlatformAdminAccessLog.count", 7 do
      get admin_fulfillment_points_path(page: 2)
    end
    assert_equal expected.drop(20), css_select("[data-admin-fulfillment-point]").map { _1["data-admin-fulfillment-point"] }
  end

  test "invalid reasons clear the previous authorization" do
    [ "", " ", "x" * 501, { invalid: "shape" } ].each do |reason|
      grant_access
      post access_admin_fulfillment_points_path, params: { access_reason: reason }
      get admin_fulfillment_point_path(@first)
      assert_redirected_to admin_fulfillment_points_path
    end
  end

  test "technical logs exclude reasons and point data" do
    output = StringIO.new
    logger = ActiveSupport::TaggedLogging.new(ActiveSupport::Logger.new(output, level: :debug))
    components = [ Rails, ActionController::Base, ActiveRecord::Base ]
    previous_loggers = components.map(&:logger)
    components.each { |component| component.logger = logger }
    post access_admin_fulfillment_points_path, params: { access_reason: "Confidential synthetic point reason" }
    get admin_fulfillment_points_path
    assert_response :success
    get admin_fulfillment_point_path(@first)
    assert_response :success
    assert_includes response.body, "Synthetic address first"
    assert_includes output.string, "[FILTERED]"
    [ "Confidential synthetic point reason", @first.name, @first.shop.name, "Synthetic address first",
      "PRIVATE instructions" ].each { |value| assert_not_includes output.string, value }
  ensure
    components&.zip(previous_loggers)&.each { |component, previous| component.logger = previous }
  end

  private
    def create_point(suffix, active:)
      seller = User.create!(email_address: "seller-point-#{suffix}@example.test", password: "password",
        email_verified_at: Time.current, seller: true)
      application = SellerApplication.create!(user: seller, status: "accepted")
      shop = Shop.create!(user: seller, seller_application: application, name: "Synthetic shop #{suffix}")
      ActsAsTenant.with_tenant(shop) do
        FulfillmentPoint.create!(name: "Synthetic point #{suffix}", mode: "pickup", active:,
          location: "Synthetic address #{suffix}", instructions: "PRIVATE instructions", fee_cents: 50)
      end
    end

    def sign_in_admin
      sign_in_as(@admin)
      Current.session.update!(mfa_verified_at: Time.current)
    end

    def grant_access
      post access_admin_fulfillment_points_path, params: { access_reason: "Synthetic consultation" }
      assert_redirected_to admin_fulfillment_points_path
    end
end
