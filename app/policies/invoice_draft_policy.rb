class InvoiceDraftPolicy < ApplicationPolicy
  def create?
    owner? && user.seller? && record.shop.closed_at.nil?
  end

  def update?
    create?
  end

  def show?
    return false unless user&.active?
    return true if owner?
    return false unless user.email_verified? && record.professional_customer

    access = record.professional_customer.professional_customer_accesses.find_by(user_id: user.id)
    access&.allows?(:can_view_invoice_drafts) && record.delivery_notes.exists? &&
      !record.delivery_notes.joins(:order).where("orders.user_id IS NULL OR orders.user_id <> ?", user.id).exists?
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless user&.active?

      owned_shops = Shop.where(user_id: user.id).select(:id)
      sellers = scope.where(shop_id: owned_shops)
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
    def owner?
      user&.active? && record.shop.user_id == user.id
    end
end
