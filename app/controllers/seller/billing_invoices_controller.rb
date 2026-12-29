module Seller
  class BillingInvoicesController < BillingRequestsController
    before_action :require_test_original

    def create
      draft = policy_scope(InvoiceDraft).find(params[:invoice_draft_id])
      authorize draft, :issue?, policy_class: BillingDocumentPolicy
      input = params.require(:billing_invoice)
      unless input.is_a?(ActionController::Parameters) && (input.keys - %w[version_id request_key fee_qualifications legal_details]).empty?
        raise ActionController::BadRequest
      end
      qualifications = input[:fee_qualifications] || []
      unless qualifications.is_a?(Array) && qualifications.all? { |choice| choice.is_a?(ActionController::Parameters) &&
          choice.keys.sort == %w[delivery_note_id evidence_reference tax_legal_reference tax_rate_percent tax_treatment] }
        raise ActionController::BadRequest
      end
      values = input.permit(:version_id, :request_key, fee_qualifications: %i[delivery_note_id evidence_reference
        tax_legal_reference tax_rate_percent tax_treatment])
      choices = values.fetch(:fee_qualifications, []).map do |choice|
        choice.to_h.symbolize_keys.merge(delivery_note_id: integer_parameter!(choice[:delivery_note_id]))
      end
      document = BillingOriginalIssuanceWorkflow.replay_invoice!(actor: Current.user, draft_id: draft.id,
        version_id: integer_parameter!(values[:version_id]), request_key: values[:request_key], fee_qualifications: choices,
        legal_details: legal_details_parameter!(input[:legal_details]))

      status = BillingAccountingPeriodStatus.for_document(document).status
      response_data = { id: document.id, number: document.number, accounting_period_status: status }
      prior_notes = document.legal_snapshot.dig("payment", "fresh_produce", "accounting_notice", "prior_exercise_note_ids")
      if prior_notes.is_a?(Array) && prior_notes.any?
        response_data[:accounting_notice] = t("invoicing.billing_prior_exercise_notice")
      end
      render json: response_data, status: :ok
    end

    def show
      invoice = load_invoice
      InvoiceDraftAccessLock.read(draft: invoice.invoice_draft) do
        BillingOriginalIssuanceWorkflow.require_enabled!
        pundit_reset!
        invoice = load_invoice
        file = BillingDocumentFile.find_by(billing_document: invoice, kind: "definitive_original_pdf")
        raise BillingDocumentFileArchive::MissingFile unless file
        bytes = file.verified_bytes!
        BillingOriginalIssuanceWorkflow.verify_test_mark!(bytes)
        response.headers["Cache-Control"] = "private, no-store"
        send_data bytes, type: "application/pdf", disposition: "attachment",
          filename: "facture-TEST-#{invoice.number}.pdf"
      end
    end

    private
      def require_test_original
        BillingOriginalIssuanceWorkflow.require_enabled!
      rescue BillingOriginalIssuanceWorkflow::Unavailable
        head :not_found
      end

      def load_invoice
        invoice = policy_scope(BillingDocument).where(kind: "invoice").includes(:invoice_draft).find(params[:id])
        authorize invoice, :show?
        invoice
      end
  end
end
