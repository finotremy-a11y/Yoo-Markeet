class AvailableFulfillmentSlotPolicy < ApplicationPolicy
  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless user&.may_perform?(:order) && ActsAsTenant.current_tenant

      scope.joins(:fulfillment_point)
        .where(fulfillment_slots: { active: true }, fulfillment_points: { active: true })
        .where("fulfillment_slots.closes_at > ?", Time.current)
        .where("fulfillment_slots.capacity > fulfillment_slots.anonymized_occupancy_count + (SELECT COUNT(*) FROM orders WHERE orders.shop_id = fulfillment_slots.shop_id AND orders.fulfillment_slot_id = fulfillment_slots.id AND orders.status IN (?))", Order::OCCUPYING_STATUSES)
    end
  end
end
