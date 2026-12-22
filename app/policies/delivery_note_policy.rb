class DeliveryNotePolicy < ApplicationPolicy
  def show?
    return false unless user&.active?
    return true if selected_owner?(record.shop)
    return true if staff_permission?(record.shop, "deliveries")
    return false unless record.professional_customer && DeliveryNote.purchased_by(user).where(id: record.id).exists?

    access = record.professional_customer.professional_customer_accesses.find_by(user_id: user.id)
    access&.allows?(:can_view_deliveries) || false
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless user&.active?

      owned_shops = Shop.where(id: owner_shop_id).select(:id)
      access = ProfessionalCustomerAccess.active.where(user_id: user.id, can_view_deliveries: true)
        .joins(:professional_customer).where(professional_customers: { archived_at: nil })
      buyer_notes = scope.purchased_by(user).where(professional_customer_id: access.select(:professional_customer_id))
      seller_notes = scope.where(shop_id: owned_shops)
      staff_shop = staff_shop_id("deliveries")
      seller_notes = seller_notes.or(scope.where(shop_id: staff_shop)) if staff_shop
      seller_notes.or(scope.where(id: buyer_notes.select(:id)))
    end
  end
end
