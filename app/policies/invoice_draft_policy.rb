class InvoiceDraftPolicy < ApplicationPolicy
  def create?
    record.shop.closed_at.nil? && ((owner? && user.seller?) || staff_for_shop?)
  end

  def update?
    create?
  end

  def show?
    return false unless user&.active?
    return true if owner?
    return true if staff_for_shop?
    return false unless user.email_verified? && record.professional_customer

    access = record.professional_customer.professional_customer_accesses.find_by(user_id: user.id)
    access&.allows?(:can_view_invoice_drafts) && record.delivery_notes.exists? &&
      !record.delivery_notes.joins(:order).where("orders.user_id IS NULL OR orders.user_id <> ?", user.id).exists?
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless user&.active?

      owned_shops = Shop.where(id: owner_shop_id).select(:id)
      sellers = scope.where(shop_id: owned_shops)
      staff_shop = staff_shop_id("invoice_drafts")
      sellers = sellers.or(scope.where(shop_id: staff_shop)) if staff_shop
      return sellers unless user.email_verified?

      access = ProfessionalCustomerAccess.active.where(user_id: user.id, can_view_invoice_drafts: true)
        .joins(:professional_customer).where(professional_customers: { archived_at: nil })
      selections = InvoiceDraftDelivery.joins(delivery_note: :order)
      own = selections.where(orders: { user_id: user.id }).select(:invoice_draft_id)
      others = selections.where("orders.user_id IS NULL OR orders.user_id <> ?", user.id).select(:invoice_draft_id)
      buyers = scope.where(professional_customer_id: access.select(:professional_customer_id), id: own).where.not(id: others)
      sellers.or(buyers)
    end
  end

  private
    def staff_for_shop?
      access = ShopAccess.resolve(user:)
      access&.staff? && access.shop.id == record.shop_id && access.allows?("invoice_drafts")
    end

    def owner?
      user&.active? && selected_owner?(record.shop)
    end
end
