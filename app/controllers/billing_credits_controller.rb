class BillingCreditsController < ApplicationController
  around_action :without_tenant

  def show
    raise ActiveRecord::RecordNotFound unless BillingFeature.enabled?

    load_credit
    InvoiceDraftAccessLock.read(draft: @credit.original_invoice.invoice_draft) do
      pundit_reset!
      load_credit
      @lines_pagy, @lines = pagy(:offset, @credit.billing_credit_lines.order(:id), page_key: "lines_page")
      @fees_pagy, @fees = pagy(:offset, @credit.billing_credit_fees.order(:id), page_key: "fees_page")
      response.headers["Cache-Control"] = "no-store"
      respond_to { |format| format.html { render :show } }
    end
  end

  private
    def load_credit
      @credit = policy_scope(BillingDocument).where(kind: "credit")
        .includes(original_invoice: :invoice_draft).find(params[:id])
      authorize @credit, :show?
    end

    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end
end
