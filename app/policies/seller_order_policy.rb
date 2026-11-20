class SellerOrderPolicy < ApplicationPolicy
  def show?
    (user&.active? && record.shop.user_id == user.id) ||
      staff_permission?(record.shop, "orders")
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless user&.active?

      owner_orders = scope.where(shop_id: Shop.where(user_id: user.id).select(:id))
      staff_shop = staff_shop_id("orders", "deliveries", "payments")
      staff_shop ? owner_orders.or(scope.where(shop_id: staff_shop)) : owner_orders
    end
  end
end
