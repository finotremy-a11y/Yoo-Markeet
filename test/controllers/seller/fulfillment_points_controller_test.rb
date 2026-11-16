require "test_helper"

class Seller::FulfillmentPointsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @seller = users(:one)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @seller.update!(seller: true)
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Ferme")
    sign_in_as(@seller)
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
end
