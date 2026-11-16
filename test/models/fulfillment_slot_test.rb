require "test_helper"

class FulfillmentSlotTest < ActiveSupport::TestCase
  setup do
    seller = users(:one)
    application = SellerApplication.create!(user: seller, status: "accepted")
    seller.update!(seller: true)
    @shop = Shop.create!(user: seller, seller_application: application, name: "Ferme")
  end

  test "a point and its slot require a valid mode, price, capacity and chronology" do
    ActsAsTenant.with_tenant(@shop) do
      point = FulfillmentPoint.new(name: "Ferme", mode: "pickup", location: "Ferme", fee_cents: 0)
      assert point.save!
      slot = point.fulfillment_slots.build(shop: @shop, starts_at: 2.days.from_now,
        ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 10)
      assert slot.valid?
      slot.capacity = 0
      assert_not slot.valid?
      slot.capacity = 1
      slot.ends_at = slot.starts_at
      assert_not slot.valid?
      point.fee_cents = -1
      assert_not point.valid?
    end
  end

  test "a slot cannot reference a point belonging to another shop" do
    seller = users(:two)
    application = SellerApplication.create!(user: seller, status: "accepted")
    seller.update!(seller: true)
    other_shop = Shop.create!(user: seller, seller_application: application, name: "Autre ferme")
    point = ActsAsTenant.with_tenant(other_shop) do
      FulfillmentPoint.create!(name: "Autre", mode: "pickup", location: "Autre", fee_cents: 0)
    end
    ActsAsTenant.with_tenant(@shop) do
      slot = FulfillmentSlot.new(fulfillment_point: point, starts_at: 2.days.from_now,
        ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 1)
      assert_not slot.valid?
      assert_includes slot.errors.attribute_names, :fulfillment_point
      assert_raises(ActiveRecord::InvalidForeignKey) do
        FulfillmentSlot.transaction(requires_new: true) { slot.save!(validate: false) }
      end
    end
  end
end
