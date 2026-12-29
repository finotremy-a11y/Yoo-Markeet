module Seller
  class BillingInvoicePreviewsController < BillingRequestsController
    before_action :require_preview_lab
    before_action :load_draft
    before_action :load_sources
    rescue_from BillingWorkflow::Invalid, with: :render_preview_error
    rescue_from BillingB2bSyntheticIssuance::Unavailable, with: :render_billing_disabled

    def new
    end

    def create
      input = params.require(:billing_invoice_preview)
      validate_parameter_keys!(input, %w[version_id fresh_produce])
      values = input[:fresh_produce]
      validate_parameter_keys!(values, %w[deliveries fiscal_year])
      values = values.deep_dup
      values[:late_approval] = nil
      deliveries = values[:deliveries]
      raise ActionController::BadRequest unless deliveries.is_a?(Array)

      deliveries.each do |delivery|
        next unless delivery.is_a?(ActionController::Parameters) &&
          delivery[:contract].is_a?(ActionController::Parameters) && delivery[:contract][:kind] == "none"

        delivery[:contract][:due_on] = nil if delivery[:contract][:due_on] == ""
      end
      @values = fresh_produce_parameter!(values)
      @result = BillingInvoicePreview.calculate!(actor: Current.user, draft_id: @draft.id,
        version_id: integer_parameter!(input[:version_id]), fresh_produce: @values)
      @sources = @result.sources
      @continuation = BillingInvoiceReview.continuation!(actor: Current.user, draft_id: @draft.id,
        version_id: @sources.version_id, fresh_produce: @values, preview: @result).token
      render :new
    rescue ActionController::BadRequest => error
      Rails.logger.info("billing_invoice_preview_invalid_parameters error=#{error.class.name}")
      @error_message = t("billing_invoice_preview.errors.invalid_parameters")
      render :new, status: :unprocessable_entity
    end

    private
      def require_preview_lab
        BillingOriginalIssuanceWorkflow.require_enabled!
        response.headers["Cache-Control"] = "private, no-store"
      end

      def load_draft
        @draft = policy_scope(InvoiceDraft).find(params[:invoice_draft_id])
        authorize @draft, :issue?, policy_class: BillingDocumentPolicy
      end

      def load_sources
        @sources = BillingInvoicePreview.sources!(actor: Current.user, draft_id: @draft.id)
      end

      def render_preview_error(error)
        Rails.logger.info("billing_invoice_preview_rejected code=#{error.code}")
        @result = nil
        message = t("billing_invoice_preview.errors.#{error.code}",
          default: t("billing_invoice_preview.errors.unavailable"))
        if @sources
          @error_message = message
          render :new, status: :unprocessable_entity
        else
          render plain: message, status: :unprocessable_entity
        end
      end
  end
end
