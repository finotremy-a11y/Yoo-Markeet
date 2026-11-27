require "test_helper"

class SellerContextTest < ActionDispatch::IntegrationTest
  WRITE_SQL = /\A\s*(INSERT|UPDATE|DELETE)\b/i

  setup do
    @owner = users(:one)
    application = SellerApplication.create!(user: @owner, status: "accepted")
    @owner.update!(seller: true)
    @shop = Shop.create!(user: @owner, seller_application: application, name: "Ferme")
    @staff = users(:two)
    ActsAsTenant.with_tenant(@shop) do
      membership = ShopStaffMembership.create!(user: @staff, accepted_at: Time.current)
      ShopStaffPermission::KEYS.each do |key|
        membership.permissions.create!(permission: key, granted_by: @owner, granted_at: Time.current)
      end
    end
  end

  test "owner keeps access to seller pages" do
    sign_in_as(@owner)
    %w[/seller/products /seller/products/new /seller/fulfillment_points /seller/posts /seller/weekly_offers
       /seller/group_requests /seller/professional_customers /shop/edit].each do |path|
      get path
      assert_response :success, path
    end
  end

  test "active collaborator with every permission cannot use any business seller route" do
    seller_entries = AccessRegistry.entries.values.select { _1.to.start_with?("seller/") && !_1.seller_permission? && !_1.seller_access? }
    sign_in_as(@staff)
    writes = capture_writes do
      seller_entries.each do |entry|
        verb, pattern = entry.key.split(" ", 2)
        path = pattern.delete_suffix("(.:format)").gsub(/:\w+/, "1")
        process verb.downcase.to_sym, path
        assert_response :not_found, entry.key
      end
    end
    assert_empty writes
  end

  test "collaborator gets no owner page outside the seller namespace" do
    sign_in_as(@staff)
    get edit_shop_path
    assert_not_equal 200, response.status
    post close_shop_path
    assert_nil @shop.reload.closed_at
    get new_group_path
    assert_not_equal 200, response.status
  end

  test "all staff permissions cannot decide real group requests reserved to the owner" do
    requests = ActsAsTenant.with_tenant(@shop) do
      %w[Accept Refuse].map do |name|
        GroupRequest.create!(requested_by: @staff, group_name: "Groupe #{name}",
          representative_name: "Représentant", representative_role: "Direction")
      end
    end
    consent = { designated_email: @staff.email_address, representative_name: "Responsable",
      representative_role: "Gérant", confirmation_channel: "Courriel" }
    original_requests = requests.map(&:attributes)
    sign_in_as(@staff)

    writes = nil
    assert_no_difference "ActionMailer::Base.deliveries.size" do
      writes = capture_writes do
        get seller_group_requests_path
        assert_response :not_found
        post accept_seller_group_request_path(requests.first), params: { consent: }
        assert_response :not_found
        post refuse_seller_group_request_path(requests.last), params: { reason: "Non retenue" }
        assert_response :not_found
      end
    end
    assert_empty writes
    assert_equal original_requests, requests.map { _1.reload.attributes }

    sign_in_as(@owner)
    assert_difference "ActionMailer::Base.deliveries.size", 1 do
      post accept_seller_group_request_path(requests.first), params: { consent: }
    end
    assert_redirected_to seller_group_requests_path
    assert_equal "accepted", requests.first.reload.status
    assert_equal @owner.id, requests.first.decided_by_id
    assert_not_nil requests.first.group_id
    post refuse_seller_group_request_path(requests.last), params: { reason: "Non retenue" }
    assert_redirected_to seller_group_requests_path
    assert_equal "refused", requests.last.reload.status
    assert_equal @owner.id, requests.last.decided_by_id
  end

  test "all staff permissions do not confer a group administrator role" do
    primary = User.create!(email_address: "staff-group-primary@example.com", password: "password",
      email_verified_at: Time.current)
    group = ActsAsTenant.with_tenant(@shop) do
      Group.create!(name: "Groupe réservé").tap do |record|
        record.group_memberships.create!(user: primary, role: "primary", joined_at: Time.current)
        record.group_memberships.create!(user: @staff, role: "member", joined_at: Time.current)
        record.update!(status: "active")
      end
    end
    sign_in_as(primary)
    get group_dashboard_path(group)
    assert_response :success

    sign_in_as(@staff)
    original_group = group.reload.attributes
    writes = capture_writes do
      get group_dashboard_path(group)
      assert_response :not_found
    end
    assert_empty writes
    assert_equal original_group, group.reload.attributes
  end

  test "all staff permissions do not confer platform administrator access" do
    admin = User.create!(email_address: "staff-platform-admin@example.com", password: "password",
      email_verified_at: Time.current)
    admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Dashboard key")
    MfaRecoveryCode.generate_for!(user: admin)
    PlatformAdminPromotion.call(user: admin)
    sign_in_as(admin)
    Current.session.update!(mfa_verified_at: Time.current)
    get admin_dashboard_path
    assert_response :success

    sign_in_as(@staff)
    Current.session.update!(mfa_verified_at: Time.current)
    writes = capture_writes do
      get admin_dashboard_path
      assert_response :forbidden
    end
    assert_empty writes
  end

  test "revocation applies to the next request" do
    sign_in_as(@staff)
    get "/carts"
    assert_response :success
    ActsAsTenant.with_tenant(@shop) do
      ShopStaffMembership.find_by!(user: @staff).update!(status: "revoked", revoked_at: Time.current, revoked_by: @owner)
    end
    assert_nil ShopAccess.resolve(user: @staff)
    get "/seller/products"
    assert_redirected_to shop_selection_path
    assert_nil Current.session.reload.selected_shop_id
  end

  test "routes outside the seller namespace keep their rules and no seller context" do
    sign_in_as(@staff)
    get "/carts"
    assert_response :success
    get "/groups"
    assert_response :success
    assert_not CartsController < SellerContext
    assert_not GroupsController < SellerContext

    sign_out
    get "/seller/products"
    assert_redirected_to new_session_path
  end

  test "seller route without registry decision is refused even to the owner" do
    with_routing do |routes|
      routes.draw do
        get "seller", to: "seller/dashboards#show", as: :seller_dashboard
        get "seller/products/export", to: "seller/products#index"
        get "seller/products", to: "seller/products#new"
      end
      sign_in_as(@owner)
      get "/seller/products/export"
      assert_response :forbidden
      get "/seller/products"
      assert_response :forbidden
    end
  end

  private
    def capture_writes
      writes = []
      callback = ->(*, payload) { writes << payload[:sql] if payload[:sql].match?(WRITE_SQL) && !payload[:sql].include?('"sessions"') }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
      writes
    end
end
