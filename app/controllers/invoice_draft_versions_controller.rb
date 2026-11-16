class InvoiceDraftVersionsController < ApplicationController
  around_action :without_tenant
  rate_limit to: 30, within: 3.minutes, only: :show, with: -> { redirect_to invoice_drafts_path, alert: t("flash.rate_limited") }

  def show
    @version = policy_scope(InvoiceDraftVersion).where(invoice_draft_id: params[:invoice_draft_id]).includes(invoice_draft: :shop).find(params[:id])
    authorize @version
    response.headers["Cache-Control"] = "no-store"
    respond_to do |format|
      format.html do
        @pagy, @rows = pagy(:offset, @version.snapshot.fetch("deliveries").flat_map do |delivery|
          delivery.fetch("content").fetch("items").map { |item| { delivery: delivery, item: item } } +
            [ { delivery: delivery, item: nil } ]
        end)
      end
      format.pdf do
        send_data DraftDocumentPdf.invoice(@version), type: "application/pdf", disposition: "attachment",
          filename: "brouillon-#{@version.invoice_draft_id}-v#{@version.number}.pdf"
      end
    end
  rescue DraftDocumentPdf::UnsupportedCharacter
    Rails.logger.warn("invoice_pdf_unsupported_character version_id=#{@version.id}")
    redirect_to invoice_draft_version_path(@version.invoice_draft_id, @version), alert: t("invoicing.pdf_unsupported")
  end

  private
    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end
end
