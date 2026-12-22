module Seller
  class InvoiceDraftVersionsController < BaseController
    around_action :with_shop
    rate_limit to: 15, within: 3.minutes, only: :create, with: -> { redirect_to invoice_drafts_path, alert: t("flash.rate_limited") }

    def create
      draft = policy_scope(InvoiceDraft).find(params[:invoice_draft_id])
      authorize draft, :update?
      version = InvoiceDraftWorkflow.generate!(actor: Current.user, draft_id: draft.id, key: params[:generation_key])
      redirect_to invoice_draft_version_path(draft, version), notice: t("invoicing.generated")
    rescue InvoiceDraftWorkflow::InvalidSource => error
      redirect_to invoice_draft_path(draft), alert: t("invoicing.source_errors.#{error.reason}")
    rescue InvoiceDraftWorkflow::InvalidSelection, InvoiceDraftWorkflow::InvalidTransition
      redirect_to invoice_draft_path(draft), alert: t("invoicing.invalid_transition")
    rescue DraftDocumentPdf::UnsupportedCharacter
      Rails.logger.warn("invoice_pdf_unsupported_character draft_id=#{draft.id}")
      redirect_to invoice_draft_path(draft), alert: t("invoicing.pdf_unsupported")
    end

    private
      def with_shop
        ActsAsTenant.with_tenant(Current.shop_access.shop) { yield }
      end
  end
end
