require "test_helper"

class Seller::FulfillmentPointsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @seller = users(:one)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @seller.update!(seller: true)
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Ferme")
    sign_in_as(@seller)
  end

  test "seller can find and complete an unknown fee basis before fiscal activation" do
    point = ActsAsTenant.with_tenant(@shop) do
      FulfillmentPoint.create!(name: "Frais à compléter", mode: "pickup", location: "Cour", fee_cents: 150)
    end
    get seller_fulfillment_points_path
    assert_includes response.body, I18n.t("fiscal_confirmation.incomplete_fee")
    assert_select "a[href='#{edit_seller_fulfillment_point_path(point)}']"
    patch seller_fulfillment_point_path(point), params: { fulfillment_point: { fee_price_basis: "ht" } }
    assert_redirected_to seller_fulfillment_point_path(point)
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "ht", point.reload.fee_price_basis
      assert_equal 150, point.fee_cents
    end
    get seller_fulfillment_points_path
    assert_not_includes response.body, I18n.t("fiscal_confirmation.incomplete_fee")
  end

  test "seller configures a point and a slot and can deactivate them" do
    get new_seller_fulfillment_point_path
    assert_response :success
    post seller_fulfillment_points_path, params: {
      fulfillment_point: { name: "Ferme", mode: "pickup", location: "Cour", fee_cents: 150, shop_id: 0 }
    }
    point = ActsAsTenant.with_tenant(@shop) { FulfillmentPoint.find_by!(name: "Ferme") }
    assert_redirected_to seller_fulfillment_point_path(point)
    assert_equal @shop.id, point.shop_id
    post seller_fulfillment_point_fulfillment_slots_path(point), params: {
      fulfillment_slot: { starts_at: "2027-01-02T10:00", ends_at: "2027-01-02T11:00",
                          closes_at: "2027-01-01T10:00", capacity: 10, shop_id: 0 }
    }
    assert_redirected_to seller_fulfillment_point_path(point)
    slot = ActsAsTenant.with_tenant(@shop) { point.fulfillment_slots.sole }
    assert_equal @shop.id, slot.shop_id
    assert_equal Time.utc(2027, 1, 2, 9), slot.starts_at
    get seller_fulfillment_point_path(point)
    assert_response :success
    assert_select "p", text: /heure de Paris/
    get edit_seller_fulfillment_point_fulfillment_slot_path(point, slot)
    assert_response :success
    patch seller_fulfillment_point_fulfillment_slot_path(point, slot), params: { fulfillment_slot: { active: false } }
    assert_redirected_to seller_fulfillment_point_path(point)
    patch seller_fulfillment_point_path(point), params: { fulfillment_point: { active: false } }
    assert_redirected_to seller_fulfillment_point_path(point)
    ActsAsTenant.with_tenant(@shop) do
      assert_not slot.reload.active?
      assert_not point.reload.active?
    end
  end

  test "invalid fields show errors and do not persist" do
    post seller_fulfillment_points_path, params: {
      fulfillment_point: { name: "Point", mode: "pickup", location: "Cour", fee_cents: "2147483648" }
    }
    assert_response :unprocessable_entity
    assert_select '[role="alert"]'
    point = ActsAsTenant.with_tenant(@shop) { FulfillmentPoint.create!(name: "Point", mode: "pickup", location: "Cour") }
    post seller_fulfillment_point_fulfillment_slots_path(point), params: {
      fulfillment_slot: { starts_at: "2027-01-02T10:00", ends_at: "2027-01-02T09:00",
                          closes_at: "2027-01-01T10:00", capacity: 0 }
    }
    assert_response :unprocessable_entity
    assert_select '[role="alert"]'
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { point.fulfillment_slots.count }
  end

  test "seller cannot access or change another shop's points or slots" do
    other = users(:two)
    application = SellerApplication.create!(user: other, status: "accepted")
    other.update!(seller: true)
    other_shop = Shop.create!(user: other, seller_application: application, name: "Autre ferme")
    point, slot = ActsAsTenant.with_tenant(other_shop) do
      point = FulfillmentPoint.create!(name: "Secret", mode: "pickup", location: "Cour")
      [ point, point.fulfillment_slots.create!(starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour,
                                                closes_at: 1.day.from_now, capacity: 1) ]
    end
    get seller_fulfillment_points_path
    assert_response :success
    assert_select "h2", text: "Secret", count: 0
    get seller_fulfillment_point_path(point)
    assert_response :not_found
    patch seller_fulfillment_point_path(point), params: { fulfillment_point: { name: "Intrusion" } }
    assert_response :not_found
    patch seller_fulfillment_point_fulfillment_slot_path(point, slot), params: { fulfillment_slot: { capacity: 100 } }
    assert_response :not_found
    assert_equal 1, ActsAsTenant.with_tenant(other_shop) { slot.reload.capacity }
  end

  test "daylight saving time gaps and overlaps cannot silently change a slot's time" do
    point = ActsAsTenant.with_tenant(@shop) { FulfillmentPoint.create!(name: "Point", mode: "pickup", location: "Cour") }
    [ "2027-03-28T02:30", "2027-10-31T02:30" ].each do |ambiguous_time|
      post seller_fulfillment_point_fulfillment_slots_path(point), params: {
        fulfillment_slot: { starts_at: ambiguous_time, ends_at: "2027-11-01T10:00",
                            closes_at: "2027-01-01T10:00", capacity: 1 }
      }
      assert_response :unprocessable_entity
      assert_select '[role="alert"]', text: /ambigu/
    end
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { point.fulfillment_slots.count }
  end

  test "a closed shop cannot manage fulfillment" do
    @shop.update!(closed_at: Time.current)
    get seller_fulfillment_points_path
    assert_response :forbidden
  end

  test "deliveries collaborator manages own points and slots but cannot access another shop" do
    staff = create_staff(%w[deliveries])
    other_owner = User.create!(email_address: "other-fulfillment-owner@example.test", password: "password",
      email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: other_owner, status: "accepted")
    other_shop = Shop.create!(user: other_owner, seller_application: application, name: "Autre ferme")
    other_point, other_slot = create_point_and_slot(other_shop)
    other_snapshot = ActsAsTenant.with_tenant(other_shop) { [ other_point.attributes, other_slot.attributes ] }
    sign_in_as(staff)

    get new_seller_fulfillment_point_path
    assert_response :success
    post seller_fulfillment_points_path, params: { fulfillment_point: { name: "Point collaborateur", mode: "pickup", location: "Cour" } }
    point = ActsAsTenant.with_tenant(@shop) { FulfillmentPoint.find_by!(name: "Point collaborateur") }
    assert_redirected_to seller_fulfillment_point_path(point)
    post seller_fulfillment_point_fulfillment_slots_path(point), params: { fulfillment_slot: slot_params }
    slot = ActsAsTenant.with_tenant(@shop) { point.fulfillment_slots.sole }
    assert_redirected_to seller_fulfillment_point_path(point)
    patch seller_fulfillment_point_path(point), params: { fulfillment_point: { name: "Point modifié" } }
    assert_redirected_to seller_fulfillment_point_path(point)
    patch seller_fulfillment_point_fulfillment_slot_path(point, slot), params: { fulfillment_slot: { capacity: 12 } }
    assert_redirected_to seller_fulfillment_point_path(point)
    assert_equal "Point modifié", ActsAsTenant.with_tenant(@shop) { point.reload.name }
    assert_equal 12, ActsAsTenant.with_tenant(@shop) { slot.reload.capacity }

    writes = capture_business_writes do
      get seller_fulfillment_point_path(other_point)
      assert_response :not_found
      get edit_seller_fulfillment_point_fulfillment_slot_path(other_point, other_slot)
      assert_response :not_found
      patch seller_fulfillment_point_path(other_point), params: { fulfillment_point: { name: "Intrusion" } }
      assert_response :not_found
      post seller_fulfillment_point_fulfillment_slots_path(other_point), params: { fulfillment_slot: slot_params }
      assert_response :not_found
      patch seller_fulfillment_point_fulfillment_slot_path(other_point, other_slot), params: { fulfillment_slot: { capacity: 99 } }
      assert_response :not_found
    end
    assert_empty writes
    assert_equal other_snapshot, ActsAsTenant.with_tenant(other_shop) { [ other_point.reload.attributes, other_slot.reload.attributes ] }
    assert_equal 1, ActsAsTenant.with_tenant(other_shop) { other_point.fulfillment_slots.count }
  end

  test "collaborator without deliveries permission is refused without business writes" do
    staff = create_staff(%w[catalog])
    point, slot = create_point_and_slot(@shop)
    snapshot = ActsAsTenant.with_tenant(@shop) { [ point.attributes, slot.attributes ] }
    sign_in_as(staff)

    writes = capture_business_writes do
      get seller_fulfillment_points_path
      assert_response :not_found
      get new_seller_fulfillment_point_path
      assert_response :not_found
      get seller_fulfillment_point_path(point)
      assert_response :not_found
      get edit_seller_fulfillment_point_fulfillment_slot_path(point, slot)
      assert_response :not_found
      post seller_fulfillment_points_path, params: { fulfillment_point: { name: "Refusé", mode: "pickup", location: "Cour" } }
      assert_response :not_found
      patch seller_fulfillment_point_path(point), params: { fulfillment_point: { name: "Refusé" } }
      assert_response :not_found
      post seller_fulfillment_point_fulfillment_slots_path(point), params: { fulfillment_slot: slot_params }
      assert_response :not_found
      patch seller_fulfillment_point_fulfillment_slot_path(point, slot), params: { fulfillment_slot: { capacity: 99 } }
      assert_response :not_found
    end
    assert_empty writes
    assert_equal snapshot, ActsAsTenant.with_tenant(@shop) { [ point.reload.attributes, slot.reload.attributes ] }
    assert_equal 1, ActsAsTenant.with_tenant(@shop) { point.fulfillment_slots.count }
  end

  test "withdrawn deliveries permission refuses submissions from previously opened forms" do
    staff = create_staff(%w[deliveries catalog])
    membership = ActsAsTenant.with_tenant(@shop) { ShopStaffMembership.find_by!(user: staff) }
    point, slot = create_point_and_slot(@shop)
    sign_in_as(staff)
    get edit_seller_fulfillment_point_path(point)
    assert_response :success
    get edit_seller_fulfillment_point_fulfillment_slot_path(point, slot)
    assert_response :success

    staff_session = Current.session
    Current.session = @seller.sessions.create!
    ShopStaffWorkflow.new(actor: @seller, shop: @shop).update_permissions!(membership.id, %w[catalog])
    Current.session = staff_session
    snapshot = ActsAsTenant.with_tenant(@shop) { [ point.reload.attributes, slot.reload.attributes ] }
    writes = capture_business_writes do
      patch seller_fulfillment_point_path(point), params: { fulfillment_point: { name: "Après retrait" } }
      assert_response :not_found
      patch seller_fulfillment_point_fulfillment_slot_path(point, slot), params: { fulfillment_slot: { capacity: 99 } }
      assert_response :not_found
      post seller_fulfillment_point_fulfillment_slots_path(point), params: { fulfillment_slot: slot_params }
      assert_response :not_found
    end
    assert_empty writes
    assert_equal snapshot, ActsAsTenant.with_tenant(@shop) { [ point.reload.attributes, slot.reload.attributes ] }
    assert_equal 1, ActsAsTenant.with_tenant(@shop) { point.fulfillment_slots.count }
  ensure
    Current.reset
  end

  private
    def create_staff(permissions)
      staff = User.create!(email_address: "fulfillment-staff@example.test", password: "password",
        email_verified_at: Time.current)
      ActsAsTenant.with_tenant(@shop) do
        membership = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
        permissions.each { |permission| membership.permissions.create!(permission: permission, granted_by: @seller, granted_at: Time.current) }
      end
      staff
    end

    def create_point_and_slot(shop)
      ActsAsTenant.with_tenant(shop) do
        point = FulfillmentPoint.create!(name: "Point existant", mode: "pickup", location: "Cour")
        slot = point.fulfillment_slots.create!(starts_at: 20.days.from_now, ends_at: 20.days.from_now + 1.hour,
          closes_at: 19.days.from_now, capacity: 10)
        [ point, slot ]
      end
    end

    def slot_params
      { starts_at: "2027-01-02T10:00", ends_at: "2027-01-02T11:00",
        closes_at: "2027-01-01T10:00", capacity: 10 }
    end

    def capture_business_writes
      writes = []
      subscriber = lambda do |_name, _start, _finish, _id, payload|
        sql = payload[:sql].to_s
        writes << sql if sql.match?(/\A\s*(INSERT|UPDATE|DELETE)\b/i) && !sql.match?(/\A\s*UPDATE\s+"sessions"/i)
      end
      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") { yield }
      writes
    end
end
