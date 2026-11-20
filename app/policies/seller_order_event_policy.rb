class SellerOrderEventPolicy < ApplicationPolicy
  Event = Data.define(:order, :action)

  def create?
    owner = user&.active? && user.seller? && record.order.shop.user_id == user.id
    return true if owner

    permission = AccessRegistry.entries.fetch(OrderWorkflow::SELLER_EVENT_ROUTE).action_permission_for(record.action)
    permission.present? && staff_permission?(record.order.shop, permission)
  end
end
