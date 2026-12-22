class DeliveryNotesController < ApplicationController
  around_action :without_tenant
  rate_limit to: 30, within: 3.minutes, only: :show, with: -> { redirect_to orders_path, alert: t("flash.rate_limited") }

  def show
    load_note
    if BillingFeature.enabled?
      InvoiceDraftAccessLock.read_delivery_note(note: @note) do
        pundit_reset!
        load_note
        render_note
      end
    else
      render_note
    end
  rescue DraftDocumentPdf::UnsupportedCharacter
    Rails.logger.warn("delivery_pdf_unsupported_character note_id=#{@note.id}")
    redirect_to delivery_note_path(@note), alert: t("invoicing.pdf_unsupported")
  end

  private
    def load_note
      @note = policy_scope(DeliveryNote).includes(:shop, :order, :professional_customer).find(params[:id])
      authorize @note
    end

    def render_note
      response.headers["Cache-Control"] = "no-store"
      respond_to do |format|
        format.html do
          @pagy, @items = pagy(:offset, @note.snapshot.fetch("items"))
          render :show
        end
        format.pdf do
          send_data DraftDocumentPdf.delivery(@note), type: "application/pdf", disposition: "attachment",
            filename: "bon-brouillon-#{@note.id}.pdf"
        end
      end
    end

    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end
end
