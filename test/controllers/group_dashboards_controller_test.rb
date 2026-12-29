require "test_helper"

class GroupDashboardsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @owner = users(:one)
    @primary = users(:two)
    @deputy = create_user("deputy")
    @member = create_user("member")
    @outsider = create_user("outsider")
    @other_owner = create_user("other-owner", seller: true)
    @shop = create_shop(@owner, "Ferme A")
    @other_shop = create_shop(@other_owner, "Ferme B")
    ActsAsTenant.with_tenant(@shop) do
      @point = FulfillmentPoint.create!(name: "Cour commune", mode: "pickup", location: "Lieu commun")
      @group = Group.create!(name: "Collectif A", fulfillment_point: @point)
      @primary_membership = @group.group_memberships.create!(user: @primary, role: "primary", joined_at: Time.current)
      @deputy_membership = @group.group_memberships.create!(user: @deputy, role: "deputy", joined_at: Time.current)
      @group.group_memberships.create!(user: @member, role: "member", joined_at: Time.current)
      @group.update!(status: "active")
    end
    ActsAsTenant.with_tenant(@other_shop) do
      @other_group = Group.create!(name: "Collectif B")
      @other_group.group_memberships.create!(user: @outsider, role: "primary", joined_at: Time.current)
      @other_group.update!(status: "active")
    end
  end

  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "only an active primary or deputy of the exact group can open its dashboard" do
    get group_dashboard_path(@group)
    assert_redirected_to new_session_path
    [ @member, @owner, @outsider ].each do |user|
      sign_in_as(user)
      get group_dashboard_path(@group)
      assert_response :not_found, user.email_address
    end
    [ @primary, @deputy ].each do |user|
      sign_in_as(user)
      get group_dashboard_path(@group)
      assert_response :success
      assert_select "h1", I18n.t("group_dashboard.title")
      get group_dashboard_path(@other_group)
      assert_response :not_found
    end
  end

  test "index offers dashboard links only to administrators, not members or sellers" do
    sign_in_as(@primary)
    get groups_path
    assert_response :success
    assert_select "a[href=?]", group_dashboard_path(@group), count: 1
    assert_select "a[href=?]", group_dashboard_path(@other_group), count: 0

    [ @member, @owner ].each do |user|
      sign_in_as(user)
      get groups_path
      assert_response :success
      assert_select "a[href=?]", group_dashboard_path(@group), count: 0
    end
  end

  test "counters include only active members and pending unexpired invitations of this group" do
    ActsAsTenant.with_tenant(@shop) do
      invitation(@group, "pending", expires_at: 1.day.from_now)
      invitation(@group, "expired", created_at: 2.days.ago, expires_at: 1.day.ago)
      invitation(@group, "accepted", expires_at: 1.day.from_now, accepted_at: Time.current)
      invitation(@group, "revoked", expires_at: 1.day.from_now, revoked_at: Time.current)
      @group.group_memberships.create!(user: @outsider, role: "member", joined_at: 1.day.ago,
        status: "left", left_at: Time.current)
    end
    ActsAsTenant.with_tenant(@other_shop) { invitation(@other_group, "other", expires_at: 1.day.from_now) }
    sign_in_as(@primary)
    get group_dashboard_path(@group)
    assert_response :success
    assert_includes response.body, "3 membres actifs, administrateurs compris"
    assert_includes response.body, "1 invitation en attente non expirée"
    assert_includes response.body, "Cour commune"
    assert_not_includes response.body, "pending@example.com"
    assert_not_includes response.body, "Collectif B"
    assert_select "form", count: 1
    assert_select "meta[name=turbo-cache-control][content=no-cache]"
    assert_select "body[data-controller=shop-context]"
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_select "aside nav a[aria-current=page][href=?]", group_dashboard_path(@group)
    assert_select "aside nav a[href=?]", group_weekly_offers_path(@group)
    assert_select "aside nav a[href=?]", buyer_dashboard_path
  end

  test "planning shows only the next confirmed upcoming delivery and no private orders" do
    past = create_delivery(@group, "passée", 1.day.ago)
    next_delivery = create_delivery(@group, "prochaine", 2.days.from_now)
    later = create_delivery(@group, "future", 3.days.from_now)
    other_delivery = create_delivery(@other_group, "autre", 1.day.from_now)
    order = ActsAsTenant.with_tenant(@shop) do
      Order.create!(user: @member, fulfillment_slot: next_delivery.current_version.fulfillment_slot,
        group: @group, weekly_offer: next_delivery.weekly_offer, group_delivery: next_delivery,
        group_delivery_version: next_delivery.current_version, submission_key: "private-order", summary_digest: "digest",
        summary: { private_detail: "Détail confidentiel" }, subtotal_cents: 123456, fee_cents: 0, total_cents: 123456)
    end
    sign_in_as(@primary)
    get group_dashboard_path(@group)
    assert_response :success
    assert_select "a[href=?]", group_delivery_path(next_delivery), count: 1
    [ past, later, other_delivery ].each { assert_select "a[href=?]", group_delivery_path(_1), count: 0 }
    assert_select "a[href=?]", group_group_deliveries_path(@group)
    assert_includes response.body, "Prochaine livraison confirmée"
    assert_not_includes response.body, @member.email_address
    assert_not_includes response.body, "Détail confidentiel"
    assert_select "a[href=?]", order_path(order), count: 0
    assert_select "a[href=?]", seller_order_path(order), count: 0
    assert_not_includes response.body, I18n.t("group_deliveries.private_orders")
    get order_path(order)
    assert_response :not_found
  end

  test "group conversation link follows existing authorization and group state" do
    conversation = Conversation.create!(scope_kind: "group", shop: @shop, group: @group,
      created_by: @owner, subject: "Sujet confidentiel")
    sign_in_as(@primary)
    get group_dashboard_path(@group)
    assert_select "a[href=?]", conversation_path(conversation), count: 1
    assert_not_includes response.body, "Sujet confidentiel"

    ActsAsTenant.with_tenant(@shop) { @group.update!(status: "suspended", suspended_at: Time.current) }
    get group_dashboard_path(@group)
    assert_response :success
    assert_select "a[href=?]", conversation_path(conversation), count: 1
    assert_select "a[href=?]", group_group_deliveries_path(@group), count: 0
    assert_select "aside nav a[href=?]", group_weekly_offers_path(@group), count: 0
    assert_not_includes response.body, I18n.t("groups.pending_invitations")

    ActsAsTenant.with_tenant(@shop) { @group.update!(status: "closed", suspended_at: nil) }
    get group_dashboard_path(@group)
    assert_response :success
    assert_select "a[href=?]", conversation_path(conversation), count: 0
    assert_select "a[href=?]", group_group_deliveries_path(@group), count: 0
  end

  test "suspension and removal of the administrator role take effect on the next request" do
    sign_in_as(@deputy)
    get group_dashboard_path(@group)
    assert_response :success
    ActsAsTenant.with_tenant(@shop) { @deputy_membership.update!(status: "suspended", suspended_at: Time.current) }
    get group_dashboard_path(@group)
    assert_response :not_found
    get groups_path
    assert_select "a[href=?]", group_dashboard_path(@group), count: 0

    sign_in_as(@primary)
    get group_dashboard_path(@group)
    assert_response :success
    ActsAsTenant.with_tenant(@shop) { @primary_membership.update!(role: "member") }
    get group_dashboard_path(@group)
    assert_response :not_found
  end

  test "a personal group role remains usable when a different seller shop is selected" do
    ActsAsTenant.with_tenant(@other_shop) do
      membership = ShopStaffMembership.create!(user: @primary, accepted_at: Time.current)
      membership.permissions.create!(permission: "stock", granted_by: @other_owner, granted_at: Time.current)
    end
    sign_in_as(@primary)
    get group_dashboard_path(@group)
    assert_response :success
    assert_includes response.body, "Collectif A"
    assert_not_includes response.body, "Collectif B"
    assert_equal @other_shop.id, Current.session.reload.selected_shop_id
  end

  test "group dashboard links do not add one query per group" do
    sign_in_as(@primary)
    baseline = select_count { get groups_path }
    ActsAsTenant.with_tenant(@shop) do
      10.times do |index|
        group = Group.create!(name: "Groupe supplémentaire #{index}")
        group.group_memberships.create!(user: @primary, role: "primary", joined_at: Time.current)
      end
    end
    queries = select_count { get groups_path }
    assert_response :success
    assert_select "a[href*='/admin']", count: 11
    assert_operator queries, :<=, baseline + 1
  end

  private
    def select_count
      count = 0
      callback = ->(*, payload) { count += 1 if payload[:sql].match?(/\A\s*SELECT\b/i) && payload[:name] != "SCHEMA" }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
      count
    end

    def create_user(name, seller: false)
      User.create!(email_address: "group-dashboard-#{name}@example.com", password: "password",
        email_verified_at: Time.current, seller:)
    end

    def create_shop(owner, name)
      owner.update!(seller: true)
      application = SellerApplication.create!(user: owner, status: "accepted")
      Shop.create!(user: owner, seller_application: application, name:)
    end

    def invitation(group, key, **attributes)
      group.group_invitations.create!(invited_by: group.shop.user, recipient_email: "#{key}@example.com",
        role: "member", token_digest: SecureRandom.hex(32), **attributes)
    end

    def create_delivery(group, title, time)
      ActsAsTenant.with_tenant(group.shop) do
        point = group.fulfillment_point || FulfillmentPoint.create!(name: "Autre point", mode: "pickup", location: "Cour")
        slot = point.fulfillment_slots.create!(starts_at: time, ends_at: time + 1.hour,
          closes_at: time - 1.hour, capacity: 10)
        offer = WeeklyOffer.create!(created_by: group.shop.user, title:, body: "Offre",
          week_starts_on: Date.current.beginning_of_week, orders_close_at: 1.day.from_now)
        offer.weekly_offer_targets.create!(group:)
        delivery = GroupDelivery.create!(group:, weekly_offer: offer)
        version = delivery.group_delivery_versions.create!(number: 1, fulfillment_slot: slot,
          final_fulfillment_at: time, fulfillment: { point: { name: point.name } })
        delivery.send(:apply_version!, version)
        delivery
      end
    end
end
