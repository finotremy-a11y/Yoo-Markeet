require "test_helper"

class ShopContextTest < ActionDispatch::IntegrationTest
  setup do
    @owner = users(:one)
    @other_owner = users(:two)
    @shop_a = create_shop(@owner, "Boutique A")
    @shop_b = create_shop(@other_owner, "Boutique B")
    @membership = ActsAsTenant.with_tenant(@shop_b) do
      membership = ShopStaffMembership.create!(user: @owner, accepted_at: Time.current)
      membership.permissions.create!(permission: "catalog", granted_by: @other_owner, granted_at: Time.current)
      membership
    end
    @product_a = ActsAsTenant.with_tenant(@shop_a) { Product.create!(name: "Produit A") }
    @product_b = ActsAsTenant.with_tenant(@shop_b) { Product.create!(name: "Produit B") }
    @customer = User.create!(email_address: "selector-customer@example.com", password: "password",
      email_verified_at: Time.current)
    Current.session = @owner.sessions.create!(selected_shop_id: @shop_a.id, shop_context_version: 1)
    @shop_conversation = ConversationWorkflow.create!(actor: @owner, scope_kind: "shop", shop: @shop_a,
      recipient: @customer, subject: "Boutique A")
    @personal_conversation = ConversationWorkflow.create!(actor: @owner, scope_kind: "direct",
      recipient: @customer, subject: "Personnel")
    Current.reset
    sign_in_as(@owner)
    @session = Current.session
  end

  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "old forms are refused after A to B and A to B to A" do
    select(@shop_a, 0)
    get edit_seller_product_path(@product_a)
    assert_response :success
    assert_select "input[name=shop_context_version][value='2']"
    assert_select "meta[name=turbo-cache-control][content=no-cache]"
    assert_includes response.headers["Cache-Control"], "no-store"

    select(@shop_b, 2)
    get edit_seller_product_path(@product_a)
    assert_response :not_found
    get edit_seller_product_path(@product_b)
    assert_response :success
    assert_select "input[name=shop_context_version][value='3']"
    patch seller_product_path(@product_b), params: { shop_context_version: "2", product: { name: "Ancien B" } }
    assert_response :conflict
    assert_equal "Produit B", @product_b.reload.name

    select(@shop_a, 3)
    patch seller_product_path(@product_a), params: { shop_context_version: "2", product: { name: "Ancien A" } }
    assert_response :conflict
    assert_equal "Produit A", @product_a.reload.name
    patch seller_product_path(@product_a), params: { shop_context_version: "4", product: { name: "Nouveau A" } }
    assert_redirected_to seller_products_path
    assert_equal "Nouveau A", @product_a.reload.name
  end

  test "direct seller objects follow the selected shop without losing personal conversations" do
    select(@shop_a, 0)
    get conversation_path(@shop_conversation)
    assert_response :success
    assert_select "input[name=shop_context_version][value='2']"
    select(@shop_b, 2)
    get conversation_path(@shop_conversation)
    assert_response :not_found
    assert_no_difference "Message.count" do
      post conversation_messages_path(@shop_conversation), params: {
        shop_context_version: "2", message: { body: "Ancien message", idempotency_key: "old-message" }
      }
    end
    assert_response :conflict
    get conversation_path(@personal_conversation)
    assert_response :success
    post conversation_messages_path(@personal_conversation), params: {
      shop_context_version: "2", message: { body: "Message personnel", idempotency_key: "personal-message" }
    }
    assert_redirected_to conversation_path(@personal_conversation)
    get seller_orders_path
    assert_response :not_found
  end

  test "a stale communication form cannot write after returning to the first shop" do
    select(@shop_a, 0)
    get new_communication_path(scope_kind: "shop")
    assert_response :success
    assert_select "input[name=shop_context_version][value='2']"
    select(@shop_b, 2)
    select(@shop_a, 3)
    assert_no_difference "Communication.count" do
      post communications_path, params: { shop_context_version: "2", communication: {
        scope_kind: "shop", category: "group_announcements", target_kind: "groups",
        subject: "Ancienne annonce", body: "Ancien contenu", idempotency_key: "old-communication"
      } }
    end
    assert_response :conflict
  end

  test "a personal group administrator keeps access without inheriting the other shop's owner rights" do
    member_group, owner_group = ActsAsTenant.with_tenant(@shop_a) do
      group = Group.create!(name: "Groupe personnel")
      group.group_memberships.create!(user: @owner, role: "primary", status: "active", joined_at: Time.current)
      group.update!(status: "active")
      [ group, Group.create!(name: "Groupe sans adhésion") ]
    end
    select(@shop_b, 0)
    get group_path(member_group)
    assert_response :success
    patch group_path(member_group), params: { group: { name: "Groupe personnel modifié" } }
    assert_redirected_to group_path(member_group)
    assert_equal "Groupe personnel modifié", member_group.reload.name
    get group_path(owner_group)
    assert_response :not_found
  end

  test "an automatically selected shop is not replaced when its membership is revoked" do
    staff = User.create!(email_address: "selector-auto@example.com", password: "password", email_verified_at: Time.current)
    membership = ActsAsTenant.with_tenant(@shop_a) do
      membership = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      membership.permissions.create!(permission: "catalog", granted_by: @owner, granted_at: Time.current)
      membership
    end
    sign_in_as(staff)
    staff_session = Current.session
    get seller_products_path
    assert_response :success
    assert_equal @shop_a.id, staff_session.reload.selected_shop_id
    ActsAsTenant.with_tenant(@shop_a) do
      membership.update!(status: "revoked", revoked_at: Time.current, revoked_by: @owner)
    end
    ActsAsTenant.with_tenant(@shop_b) do
      membership = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      membership.permissions.create!(permission: "catalog", granted_by: @other_owner, granted_at: Time.current)
    end
    get seller_products_path
    assert_redirected_to shop_selection_path
    assert_nil staff_session.reload.selected_shop_id
    assert_equal 2, staff_session.shop_context_version
    follow_redirect!
    assert_select "input[type=radio][checked]", count: 0
  end

  test "a cleared automatic selection never falls back to another shop" do
    owner = User.create!(email_address: "selector-cleared@example.com", password: "password", email_verified_at: Time.current)
    original_shop = create_shop(owner, "Boutique temporaire")
    sign_in_as(owner)
    owner_session = Current.session
    get seller_products_path
    assert_response :success
    assert_equal 1, owner_session.reload.shop_context_version
    ActsAsTenant.with_tenant(@shop_b) do
      membership = ShopStaffMembership.create!(user: owner, accepted_at: Time.current)
      membership.permissions.create!(permission: "catalog", granted_by: @other_owner, granted_at: Time.current)
    end
    original_shop.delete
    assert_nil owner_session.reload.selected_shop_id

    get seller_products_path
    assert_redirected_to shop_selection_path
    assert_nil owner_session.reload.selected_shop_id
    follow_redirect!
    assert_select "input[type=radio][checked]", count: 0
    select(@shop_b, 1)
    patch seller_product_path(@product_b), params: { shop_context_version: "1", product: { name: "Ancien contexte" } }
    assert_response :conflict
    assert_equal "Produit B", @product_b.reload.name
  end

  test "revocation clears the selected context without choosing another shop" do
    select(@shop_b, 0)
    ActsAsTenant.with_tenant(@shop_b) do
      @membership.update!(status: "revoked", revoked_at: Time.current, revoked_by: @other_owner)
    end
    get seller_products_path
    assert_redirected_to shop_selection_path
    assert_nil @session.reload.selected_shop_id
    assert_equal 3, @session.shop_context_version
    follow_redirect!
    assert_select "input[type=radio][checked]", count: 0
    get seller_products_path
    assert_redirected_to shop_selection_path
  end

  private
    def create_shop(user, name)
      user.update!(seller: true)
      application = SellerApplication.create!(user:, status: "accepted")
      Shop.create!(user:, seller_application: application, name:)
    end

    def select(shop, version)
      patch shop_selection_path, params: { shop_selection: { shop_id: shop.id, version: } }
      assert_response :see_other
    end
end
