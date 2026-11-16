class InvoiceDraftVersionPolicy < ApplicationPolicy
  def show?
    InvoiceDraftPolicy.new(user, record.invoice_draft).show?
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      scope.where(invoice_draft_id: InvoiceDraftPolicy::Scope.new(user, InvoiceDraft).resolve.select(:id))
    end
  end
end
