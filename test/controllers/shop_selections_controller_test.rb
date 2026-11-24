require "test_helper"

class ShopSelectionsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @owner = users(:one)
    @other_owner = users(:two)
    @shop = create_shop(@owner, "Ferme principale")
    @other_shop = create_shop(@other_owner, "Autre ferme")
    @staff = User.create!(email_address: "shop-selector@example.com", password: "password",
      email_verified_at: Time.current)
    [ @shop, @other_shop ].each do |shop|
      ActsAsTenant.with_tenant(shop) do
        ShopStaffMembership.create!(user: @staff, accepted_at: Time.current)
      end
    end
    sign_in_as(@staff)
    @session = Current.session
  end

  test "selector requires authentication and at least one accessible shop" do
    sign_out
    get shop_selection_path
    assert_redirected_to new_session_path

    outsider = User.create!(email_address: "no-shop@example.com", password: "password",
      email_verified_at: Time.current)
    sign_in_as(outsider)
    get shop_selection_path
    assert_response :forbidden
    patch shop_selection_path, params: selection(@shop)
    assert_response :forbidden
  end

  test "shows accessible shops without selecting one implicitly" do
    get shop_selection_path
    assert_response :success
    assert_select "h1", I18n.t("shop_selection.title")
    assert_select "input[type=radio][name='shop_selection[shop_id]']", count: 2
    assert_select "input[type=radio][checked]", count: 0
    assert_select "input[name='shop_selection[version]'][value='0']"
    assert_select "a[href=?]", shop_selection_path
    assert_nil @session.reload.selected_shop_id
  end

  test "selects an accessible shop and redirects with its name" do
    patch shop_selection_path, params: selection(@other_shop)
    assert_response :see_other
    assert_redirected_to shop_selection_path
    assert_equal @other_shop.id, @session.reload.selected_shop_id
    assert_equal 2, @session.shop_context_version
    assert_includes flash[:notice], @other_shop.name

    follow_redirect!
    assert_select "input[type=radio][checked][value=?]", @other_shop.id.to_s
    assert_select "input[name='shop_selection[version]'][value='2']"
  end

  test "invalid and malformed selections never choose another shop" do
    [ { shop_selection: { shop_id: -1, version: 0 } }, {}, { shop_selection: "invalid" } ].each do |parameters|
      patch shop_selection_path, params: parameters
      assert_response :unprocessable_entity
      assert_select "[role=alert]", I18n.t("shop_selection.errors.invalid")
      assert_select "input[type=radio][checked]", count: 0
      assert_nil @session.reload.selected_shop_id
      assert_equal 0, @session.shop_context_version
    end
  end

  test "rejects a stale tab and refreshes the form version without overwriting the selection" do
    @session.update!(selected_shop_id: @shop.id, shop_context_version: 1)
    patch shop_selection_path, params: selection(@other_shop)
    assert_response :conflict
    assert_select "[role=alert]", I18n.t("shop_selection.errors.stale")
    assert_select "input[name='shop_selection[version]'][value='1']"
    assert_select "input[type=radio][checked]", count: 0
    assert_equal @shop.id, @session.reload.selected_shop_id
    assert_equal 1, @session.shop_context_version
  end

  test "revoked access cannot be selected and never falls back to the remaining shop" do
    ActsAsTenant.with_tenant(@other_shop) do
      ShopStaffMembership.find_by!(user: @staff).update!(status: "revoked",
        revoked_at: Time.current, revoked_by: @other_owner)
    end
    patch shop_selection_path, params: selection(@other_shop)
    assert_response :unprocessable_entity
    assert_select "input[type=radio]", count: 1
    assert_select "input[type=radio][checked]", count: 0
    assert_nil @session.reload.selected_shop_id
  end

  test "closed shops remain selectable only for their owner as history" do
    @shop.update!(closed_at: Time.current)
    @owner.update!(seller: false)
    get shop_selection_path
    assert_response :success
    assert_select "input[type=radio][value=?]", @shop.id.to_s, count: 0

    sign_in_as(@owner)
    owner_session = Current.session
    get shop_selection_path
    assert_response :success
    assert_select "input[type=radio][value=?]", @shop.id.to_s
    assert_select "span", I18n.t("shop_selection.closed_history")
    assert_select "a[href=?]", shop_selection_path

    put shop_selection_path, params: { shop_selection: { shop_id: @shop.id, version: owner_session.reload.shop_context_version } }
    assert_response :see_other
    assert_equal @shop.id, owner_session.reload.selected_shop_id
    assert_equal I18n.t("shop_selection.selected_history", name: @shop.name), flash[:notice]
  end

  private
    def create_shop(owner, name)
      owner.update!(seller: true)
      application = SellerApplication.create!(user: owner, status: "accepted")
      Shop.create!(user: owner, seller_application: application, name:)
    end

    def selection(shop)
      { shop_selection: { shop_id: shop.id, version: 0 } }
    end
end
