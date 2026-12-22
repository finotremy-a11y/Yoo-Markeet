class BillingHistoricalAuditCasePolicy < ApplicationPolicy
  def show?
    owner_with_invoice_access?
  end

  def create?
    owner_with_invoice_access?
  end

  def record?
    owner_with_invoice_access?
  end

  def approve?
    owner_with_invoice_access?
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless BillingFeature.enabled? && user&.active? && user.seller?

      shop_id = owner_shop_id
      return scope.none unless shop_id

      invoices = BillingDocumentPolicy::Scope.new(user, BillingDocument.where(shop_id:)).resolve
      scope.where(shop_id:, invoice_id: invoices.select(:id))
    end
  end

  private
    def owner_with_invoice_access?
      return false unless BillingFeature.enabled? && user&.active? && user.seller? &&
        record.is_a?(BillingHistoricalAuditCase) && selected_owner?(record.shop)

      invoice = BillingDocumentPolicy::Scope.new(user, BillingDocument.where(id: record.invoice_id)).resolve.first
      invoice&.kind == "invoice" && BillingDocumentPolicy.new(user, invoice).show?
    end
end
