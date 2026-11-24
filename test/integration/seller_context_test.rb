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
