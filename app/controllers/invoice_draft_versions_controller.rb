class InvoiceDraftVersionsController < ApplicationController
  around_action :without_tenant
  rate_limit to: 30, within: 3.minutes, only: :show, with: -> { redirect_to invoice_drafts_path, alert: t("flash.rate_limited") }

  def show
    load_version
    InvoiceDraftAccessLock.read(draft: @version.invoice_draft) do
      pundit_reset!
      load_version
      render_version
    end
  rescue DraftDocumentPdf::UnsupportedCharacter
    Rails.logger.warn("invoice_pdf_unsupported_character version_id=#{@version.id}")
    redirect_to invoice_draft_version_path(@version.invoice_draft_id, @version), alert: t("invoicing.pdf_unsupported")
  end

  private
    def load_version
      @version = policy_scope(InvoiceDraftVersion).where(invoice_draft_id: params[:invoice_draft_id]).includes(invoice_draft: :shop).find(params[:id])
      authorize @version
    end

    def render_version
      deliveries = @version.snapshot.fetch("deliveries")
      raise ArgumentError, "Invalid deliveries in invoice draft snapshot" unless deliveries.is_a?(Array) && deliveries.any?

      ids = deliveries.map { |delivery| delivery.fetch("note_id") }
      unless ids.uniq.size == ids.size && ids.all? { |id| id.is_a?(Integer) && id.positive? }
        raise ArgumentError, "Invalid delivery note identifier in invoice draft snapshot"
      end

      readable_ids = InvoiceDraftReadableNotes.restrict(policy_scope(DeliveryNote), user: Current.user)
        .where(id: ids, shop_id: @version.invoice_draft.shop_id)
        .where(id: @version.invoice_draft.delivery_notes.select(:id)).pluck(:id).to_set
      visible_deliveries = deliveries.select { |delivery| readable_ids.include?(delivery.fetch("note_id")) }
      @masked_sources = visible_deliveries.size != deliveries.size
      response.headers["Cache-Control"] = "no-store"
      respond_to do |format|
        format.html do
          @pagy, @rows = pagy(:offset, visible_deliveries.flat_map do |delivery|
            delivery.fetch("content").fetch("items").map { |item| { delivery: delivery, item: item } } +
              [ { delivery: delivery, item: nil } ]
          end)
          render :show
        end
        format.pdf do
          send_data DraftDocumentPdf.invoice(@version, deliveries: visible_deliveries, masked: @masked_sources), type: "application/pdf", disposition: "attachment",
            filename: "brouillon-#{@version.invoice_draft_id}-v#{@version.number}.pdf"
        end
      end
    end

    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end
end
