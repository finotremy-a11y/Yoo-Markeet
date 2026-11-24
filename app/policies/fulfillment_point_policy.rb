class FulfillmentPointPolicy < ApplicationPolicy
  def create?
    owner? || staff_permission?(record.shop, "deliveries")
  end

  def show?
    create?
  end

  def update?
    create?
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless user&.active?

      owner_points = scope.where(shop_id: Shop.where(id: owner_shop_id, closed_at: nil).select(:id))
      staff_shop = staff_shop_id("deliveries")
      staff_shop ? owner_points.or(scope.where(shop_id: staff_shop)) : owner_points
    end
  end

  private
    def owner?
      user&.active? && user.seller? && selected_owner?(record.shop) && record.shop.closed_at.nil?
    end
end
