require "test_helper"

class Admin::OrdersControllerTest < ActionDispatch::IntegrationTest
  setup do
    @admin = users(:one)
    @admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Orders key")
    MfaRecoveryCode.generate_for!(user: @admin)
    PlatformAdminPromotion.call(user: @admin)
    @buyer = users(:two)
    @first = create_order("first")
    @second = create_order("second")
    sign_in_admin
  end

  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "dedicated reason is required before listing or opening a direct link" do
    post access_admin_accounts_path, params: { access_reason: "Other consultation" }
    assert_no_difference "PlatformAdminAccessLog.count" do
      get admin_orders_path
      assert_response :success
      assert_select "[data-admin-order]", count: 0
      get admin_order_path(@first)
      assert_redirected_to admin_orders_path
    end
    assert_not_includes response.body, @first.shop.name
  end

  test "only an administrator with MFA can open the list and details" do
    sign_out
    get admin_orders_path
    assert_redirected_to new_session_path
    post access_admin_orders_path, params: { access_reason: "Synthetic consultation" }
    assert_redirected_to new_session_path
    sign_in_as(@buyer)
    Current.session.update!(mfa_verified_at: Time.current)
    assert_no_difference "PlatformAdminAccessLog.count" do
      get admin_orders_path
      assert_response :forbidden
      get admin_order_path(@first)
      assert_response :forbidden
      post access_admin_orders_path, params: { access_reason: "Synthetic consultation" }
      assert_response :forbidden
    end
    sign_in_admin
    grant_access
    Current.session.update!(mfa_verified_at: nil)
    get admin_orders_path
    assert_redirected_to new_session_path
  end

  test "list and detail audit visible orders shops and lines without exposing buyer or payment" do
    grant_access
    ActsAsTenant.current_tenant = @first.shop
    before = ActsAsTenant.without_tenant { Order.order(:id).map(&:attributes) }
    assert_no_enqueued_jobs do
      assert_no_difference "ActionMailer::Base.deliveries.size" do
        assert_difference "PlatformAdminAccessLog.count", 5 do
          get admin_orders_path(status: "all")
        end
      end
    end
    assert_response :success
    assert_same @first.shop, ActsAsTenant.current_tenant
    assert_select "[data-admin-order]", count: 2
    assert_includes response.body, @first.shop.name
    assert_includes response.body, @second.shop.name
    assert_not_includes response.body, @buyer.email_address
    assert_equal before, ActsAsTenant.without_tenant { Order.order(:id).map(&:attributes) }
    assert_difference "PlatformAdminAccessLog.count", 3 do
      get admin_order_path(@second)
    end
    assert_response :success
    assert_includes response.body, "Synthetic product second"
    assert_not_includes response.body, "Synthetic product first"
    assert_not_includes response.body, @buyer.email_address
    assert_not_includes response.body, "PRIVATE address"
    assert_select "[data-admin-order-item]", count: 1
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_equal "no-referrer", response.headers["Referrer-Policy"]
    assert_select "meta[name=turbo-cache-control][content=no-cache]"
    assert_equal %w[Order Shop OrderItem], PlatformAdminAccessLog.order(:id).last(3).map(&:subject_type)
    assert_not_includes PlatformAdminAccessLog.order(:id).last(3).map(&:attributes).to_s, @buyer.email_address
  end

  test "invalid filter and revoked or expired reason do not disclose" do
    grant_access
    [ "invalid", { invalid: "shape" } ].each do |status|
      assert_no_difference "PlatformAdminAccessLog.count" do
        get admin_orders_path, params: { status: }
      end
      assert_response :bad_request
    end
    travel 10.minutes do
      get admin_order_path(@first)
      assert_redirected_to admin_orders_path
    end
    grant_access
    @admin.update!(platform_admin: false)
    get admin_order_path(@first)
    assert_response :forbidden
    assert_not_includes response.body, @first.shop.name
  end

  test "journal failure rolls back page and detail before disclosure" do
    grant_access
    original = PlatformAdminAccessLog.method(:record_access!)
    PlatformAdminAccessLog.define_singleton_method(:record_access!) do |**attributes|
      original.call(**attributes)
      raise ActiveRecord::StatementInvalid, "private audit failure"
    end
    [ admin_orders_path, admin_order_path(@first) ].each do |path|
      assert_no_difference "PlatformAdminAccessLog.count" do
        get path
      end
      assert_response :service_unavailable
      assert_not_includes response.body, "private audit failure"
      assert_not_includes response.body, @first.shop.name
    end
  ensure
    PlatformAdminAccessLog.define_singleton_method(:record_access!, original) if original
  end

  test "detail pagination audits only displayed lines" do
    ActsAsTenant.with_tenant(@first.shop) do
      item = @first.order_items.first
      21.times do |index|
        product = Product.create!(name: "Synthetic extra #{index}", unit_code: "piece", minimum_quantity: 1,
          quantity_step: 1, published: true)
        item.dup.tap { |copy| copy.product = product; copy.stock_reservation = nil; copy.save! }
      end
    end
    expected = ActsAsTenant.without_tenant { @first.order_items.order(:id).pluck(:id).map(&:to_s) }
    grant_access
    assert_difference "PlatformAdminAccessLog.count", 22 do
      get admin_order_path(@first)
    end
    assert_equal expected.first(20), css_select("[data-admin-order-item]").map { _1["data-admin-order-item"] }
    assert_difference "PlatformAdminAccessLog.count", 4 do
      get admin_order_path(@first, page: 2)
    end
    assert_equal expected.drop(20), css_select("[data-admin-order-item]").map { _1["data-admin-order-item"] }
  end

  test "invalid reasons clear the previous authorization" do
    [ "", " ", "x" * 501, { invalid: "shape" } ].each do |reason|
      grant_access
      post access_admin_orders_path, params: { access_reason: reason }
      get admin_order_path(@first)
      assert_redirected_to admin_orders_path
    end
  end

  test "seller collaborator and group administrator cannot consult any administrative domain" do
    shop = @first.shop
    seller = shop.user
    staff = User.create!(email_address: "consultation-staff@example.test", password: "password",
      email_verified_at: Time.current)
    group_admin = User.create!(email_address: "consultation-group@example.test", password: "password",
      email_verified_at: Time.current)
    point = ActsAsTenant.with_tenant(shop) do
      membership = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      membership.permissions.create!(permission: "orders", granted_by: seller, granted_at: Time.current)
      group = Group.create!(name: "Synthetic consultation group")
      group.group_memberships.create!(user: group_admin, role: "primary", joined_at: Time.current)
      group.update!(status: "active")
      FulfillmentPoint.first!
    end
    routes = [
      [ :get, admin_accounts_path ], [ :post, access_admin_accounts_path ],
      [ :get, admin_orders_path ], [ :get, admin_order_path(@first) ], [ :post, access_admin_orders_path ],
      [ :get, admin_fulfillment_points_path ], [ :get, admin_fulfillment_point_path(point) ],
      [ :post, access_admin_fulfillment_points_path ]
    ]

    [ seller, staff, group_admin ].each do |actor|
      sign_in_as(actor)
      Current.session.update!(mfa_verified_at: Time.current)
      assert_no_enqueued_jobs do
        assert_no_difference "ActionMailer::Base.deliveries.size" do
          assert_no_difference "PlatformAdminAccessLog.count" do
            routes.each do |method, path|
              method == :get ? get(path) : post(path, params: { access_reason: "Synthetic reason" })
              assert_response :forbidden, "#{actor.id}: #{method} #{path}"
              assert_not_includes response.body, "Synthetic product first"
              assert_not_includes response.body, "PRIVATE address"
            end
          end
        end
      end
    end
  end

  test "technical logs exclude reasons and order data" do
    output = StringIO.new
    logger = ActiveSupport::TaggedLogging.new(ActiveSupport::Logger.new(output, level: :debug))
    components = [ Rails, ActionController::Base, ActiveRecord::Base ]
    previous_loggers = components.map(&:logger)
    components.each { |component| component.logger = logger }
    post access_admin_orders_path, params: { access_reason: "Confidential synthetic order reason" }
    get admin_orders_path
    assert_response :success
    get admin_order_path(@first)
    assert_response :success
    assert_includes response.body, "Synthetic product first"
    assert_includes output.string, "[FILTERED]"
    [ "Confidential synthetic order reason", "Synthetic product first", @first.shop.name,
      @buyer.email_address, "PRIVATE address" ].each { |value| assert_not_includes output.string, value }
  ensure
    components&.zip(previous_loggers)&.each { |component, previous| component.logger = previous }
  end

  private
    def create_order(suffix)
      seller = User.create!(email_address: "seller-order-#{suffix}@example.test", password: "password",
        email_verified_at: Time.current, seller: true)
      application = SellerApplication.create!(user: seller, status: "accepted")
      shop = Shop.create!(user: seller, seller_application: application, name: "Synthetic shop #{suffix}")
      Current.session = seller.sessions.create!
      ActsAsTenant.with_tenant(shop) do
        product = Product.create!(name: "Synthetic product #{suffix}", unit_code: "piece", minimum_quantity: 1,
          quantity_step: 1, published: true)
        ProductPricing.replace_rules!(product:, actor: seller, values: { "base" => "2.00" })
        ProductInventory.adjust!(product:, quantity: 3, movement_type: "receipt", reason: "Synthetic", actor: seller)
        point = FulfillmentPoint.create!(name: "Synthetic point", mode: "pickup", location: "PRIVATE address", fee_cents: 50)
        slot = point.fulfillment_slots.create!(shop:, starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour,
          closes_at: 1.day.from_now, capacity: 2)
        cart = Cart.create!(user: @buyer)
        cart.cart_items.create!(product:, quantity: 1)
        Current.session = @buyer.sessions.create!
        preview = OrderSubmission.prepare!(actor: @buyer, cart_id: cart.id, slot_id: slot.id)
        OrderSubmission.call(actor: @buyer, accepted_token: preview.fetch(:token))
      end
    end

    def sign_in_admin
      sign_in_as(@admin)
      Current.session.update!(mfa_verified_at: Time.current)
    end

    def grant_access
      post access_admin_orders_path, params: { access_reason: "Synthetic consultation" }
      assert_redirected_to admin_orders_path
    end
end
