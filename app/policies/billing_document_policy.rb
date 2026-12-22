class BillingDocumentPolicy < ApplicationPolicy
  def issue?
    BillingFeature.enabled? && record.is_a?(InvoiceDraft) && selected_owner?(record.shop) &&
      InvoiceDraftPolicy.new(user, record).update?
  end

  def credit?
    BillingFeature.enabled? && record.is_a?(BillingDocument) && record.kind == "invoice" &&
      selected_owner?(record.shop) &&
      InvoiceDraftPolicy.new(user, record.invoice_draft).update? &&
      Scope.new(user, BillingDocument.where(id: record.id)).resolve.exists?
  end

  def show?
    BillingFeature.enabled? && record.is_a?(BillingDocument) &&
      Scope.new(user, BillingDocument.where(id: record.id)).resolve.exists?
  end

  def email?
    BillingFeature.enabled? && record.is_a?(BillingDocument) && record.kind == "invoice" &&
      selected_owner?(record.shop) && Scope.new(user, BillingDocument.where(id: record.id)).resolve.exists?
  end

  def retry_simulation?
    BillingEmailLab.enabled? && record.is_a?(BillingDocument) && %w[invoice credit].include?(record.kind) &&
      selected_owner?(record.shop) && Scope.new(user, BillingDocument.where(id: record.id)).resolve.exists?
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless BillingFeature.enabled? && user&.active?

      drafts = InvoiceDraftPolicy::Scope.new(user, InvoiceDraft).resolve
      readable = InvoiceDraftReadableNotes.restrict(DeliveryNotePolicy::Scope.new(user, DeliveryNote).resolve, user: user)
      sources = BillingDocumentDelivery.all
      hidden = sources.where.not(delivery_note_id: readable.select(:id))
      invoices = BillingDocument.where(kind: "invoice", invoice_draft_id: drafts.select(:id), id: sources.select(:billing_document_id))
        .where.not(id: hidden.select(:billing_document_id))
      scope.where(kind: "invoice", id: invoices.select(:id))
        .or(scope.where(kind: "credit", original_invoice_id: invoices.select(:id)))
    end
  end
end
