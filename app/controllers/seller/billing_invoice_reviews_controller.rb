module Seller
  class BillingInvoiceReviewsController < BillingRequestsController
    include BillingInvoiceReviewParameters

    before_action :require_review_lab
    before_action :load_draft
    rate_limit to: 15, within: 3.minutes, only: %i[prepare review confirm],
      with: -> { render plain: t("flash.rate_limited"), status: :too_many_requests }

    rescue_from BillingWorkflow::Invalid, with: :render_review_error
    rescue_from BillingB2bSyntheticIssuance::Unavailable, with: :render_billing_disabled

    def prepare
      input = params.require(:billing_invoice_review)
      validate_parameter_keys!(input, %w[continuation])
      load_preparation!(input[:continuation])
      render :new
    rescue ActionController::BadRequest => error
      render_bad_parameters(error)
    end

    def review
      @entered = params.require(:billing_invoice_review)
      load_preparation!(@entered[:continuation])
      details, qualifications = review_details!(@entered, preparation: @preparation)
      @review = BillingInvoiceReview.review!(actor: Current.user, draft_id: @draft.id,
        version_id: @preparation.version_id, legal_details: details, fee_qualifications: qualifications)
      render :review
    rescue ActionController::BadRequest => error
      render_bad_parameters(error)
    end

    def confirm
      input = params.require(:billing_invoice_review)
      validate_parameter_keys!(input, %w[confirmed token])
      document = BillingInvoiceReview.confirm!(actor: Current.user, draft_id: @draft.id,
        token: input[:token], confirmed: boolean_parameter!(input[:confirmed]))
      @number = document.number
      render :confirmed
    rescue ActionController::BadRequest => error
      render_bad_parameters(error)
    end

    private
      def require_review_lab
        BillingOriginalIssuanceWorkflow.require_enabled!
        response.headers["Cache-Control"] = "private, no-store"
      end

      def load_draft
        @draft = policy_scope(InvoiceDraft).find(params[:invoice_draft_id])
        authorize @draft, :issue?, policy_class: BillingDocumentPolicy
      end

      def load_preparation!(token)
        @preparation = BillingInvoiceReview.resume!(actor: Current.user, draft_id: @draft.id, token:)
        @continuation = @preparation.token
        @context = @preparation.context.merge(fee_qualifications: @preparation.context.fetch(:fee_requirements).map do |entry|
          options = entry.fetch(:qualifications).each_with_index.map do |choice, index|
            treatment = t("billing_invoice_review.treatments.#{choice.fetch(:tax_treatment)}")
            reference = choice[:tax_legal_reference].presence || t("billing_invoice_review.no_tax_reference")
            [ t("billing_invoice_review.fee_option", treatment:, reference:), index.to_s ]
          end
          { note_id: entry.fetch(:note_id), rate: entry.fetch(:rate), options: }
        end)
      end

      def render_bad_parameters(error)
        Rails.logger.info("billing_invoice_review_invalid_parameters error=#{error.class.name}")
        render_error_message(t("billing_invoice_review.invalid"))
      end

      def render_review_error(error)
        Rails.logger.info("billing_invoice_review_rejected code=#{error.code}")
        fallback = action_name == "confirm" ? "billing_invoice_review.errors.stale_review" : "billing_invoice_review.invalid"
        message = t("billing_invoice_review.errors.#{error.code}", default: t(fallback))
        render_error_message(message)
      end

      def render_error_message(message)
        @error_message = message
        if @preparation && action_name == "review"
          render :new, status: :unprocessable_entity
        else
          render :error, status: :unprocessable_entity
        end
      end
  end
end
