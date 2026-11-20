class DeliveryNotePolicy < ApplicationPolicy
  def show?
    return false unless user&.active?
    return true if record.shop.user_id == user.id
    return true if staff_permission?(record.shop, "deliveries")
    return false unless record.order.user_id == user.id && record.professional_customer

    access = record.professional_customer.professional_customer_accesses.find_by(user_id: user.id)
    access&.allows?(:can_view_deliveries) || false
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless user&.active?

      owned_shops = Shop.where(user_id: user.id).select(:id)
      access = ProfessionalCustomerAccess.active.where(user_id: user.id, can_view_deliveries: true)
        .joins(:professional_customer).where(professional_customers: { archived_at: nil })
      buyer_notes = scope.joins(:order).where(orders: { user_id: user.id }, professional_customer_id: access.select(:professional_customer_id))
      seller_notes = scope.where(shop_id: owned_shops)
      staff_shop = staff_shop_id("deliveries")
      seller_notes = seller_notes.or(scope.where(shop_id: staff_shop)) if staff_shop
      seller_notes.or(scope.where(id: buyer_notes.select(:id)))
    end
  end
end
