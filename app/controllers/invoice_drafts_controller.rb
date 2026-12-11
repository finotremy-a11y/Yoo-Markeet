class InvoiceDraftsController < ApplicationController
  around_action :without_tenant

  def index
    @pagy, @drafts = pagy(:offset, policy_scope(InvoiceDraft).includes(:professional_customer).order(created_at: :desc, id: :desc))
    response.headers["Cache-Control"] = "no-store"
  end

  def show
    load_draft
    InvoiceDraftAccessLock.read(draft: @draft) do
      pundit_reset!
      load_draft
      @versions_pagy, @versions = pagy(:offset, @draft.invoice_draft_versions.order(number: :desc), page_key: "versions_page")
      sources = @draft.delivery_notes
      readable = InvoiceDraftReadableNotes.restrict(policy_scope(DeliveryNote), user: Current.user).where(id: sources.select(:id))
      @masked_sources = sources.where.not(id: readable.select(:id)).exists?
      @notes_pagy, @notes = pagy(:offset, readable.order(:id), page_key: "notes_page")
      @events_pagy, @events = pagy(:offset, @draft.invoice_draft_events.order(:id), page_key: "events_page")
      response.headers["Cache-Control"] = "no-store"
      render :show
    end
  end

  private
    def load_draft
      @draft = policy_scope(InvoiceDraft).includes(:shop, :professional_customer).find(params[:id])
      authorize @draft
    end

    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end
end
