class InvoiceDraftsController < ApplicationController
  around_action :without_tenant

  def index
    @pagy, @drafts = pagy(:offset, policy_scope(InvoiceDraft).includes(:professional_customer).order(created_at: :desc, id: :desc))
    response.headers["Cache-Control"] = "no-store"
  end

  def show
    @draft = policy_scope(InvoiceDraft).includes(:shop, :professional_customer).find(params[:id])
    authorize @draft
    @versions_pagy, @versions = pagy(:offset, @draft.invoice_draft_versions.order(number: :desc), page_key: "versions_page")
    @notes_pagy, @notes = pagy(:offset, @draft.delivery_notes.order(:id), page_key: "notes_page")
    @readable_note_ids = policy_scope(DeliveryNote).where(id: @notes.map(&:id)).pluck(:id)
    @events_pagy, @events = pagy(:offset, @draft.invoice_draft_events.order(:id), page_key: "events_page")
    response.headers["Cache-Control"] = "no-store"
  end

  private
    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end
end
