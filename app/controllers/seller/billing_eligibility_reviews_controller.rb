module Seller
  class BillingEligibilityReviewsController < BillingRequestsController
    before_action :require_review_lab
    before_action :load_incident
    rescue_from BillingEligibilityReviewSubmission::Invalid, with: :render_invalid_review
    rescue_from BillingIncident::Unavailable, BillingEmailLab::Unavailable, with: :render_billing_disabled

    def new
      @request_key = SecureRandom.uuid
      @declaration = {}
      @recipient_digest = Digest::SHA256.hexdigest(@recipient_email)
      @latest_review = BillingEligibilityReview.where(billing_incident_id: @incident.id).order(created_at: :desc, id: :desc).first
      response.headers["Cache-Control"] = "private, no-store"
    end

    def create
      input = params.require(:billing_eligibility_review)
      validate_parameter_keys!(input, %w[request_key declaration recipient_digest])
      values = input[:declaration]
      validate_parameter_keys!(values, BillingEmailLab::ELIGIBILITY_FIELDS)
      raise ActionController::BadRequest unless values.values.all? { |value| value.is_a?(String) }

      @request_key = input[:request_key]
      @recipient_digest = input[:recipient_digest]
      raise ActionController::BadRequest unless @recipient_digest.is_a?(String)
      @declaration = values.permit(*BillingEmailLab::ELIGIBILITY_FIELDS).to_h
      declaration = @declaration.dup
      %w[issuer_established recipient_established recipient_taxable consent].each do |field|
        declaration[field] = boolean_parameter!(declaration.fetch(field))
      end
      review = BillingEligibilityReviewSubmission.submit!(actor: Current.user, incident_id: @incident.id,
        request_key: @request_key, declaration:, recipient_digest: @recipient_digest)
      redirect_to new_seller_billing_incident_eligibility_review_decision_path(@incident, review),
        notice: t("billing_eligibility_reviews.submitted")
    end

    private
      def require_review_lab
        raise ActiveRecord::RecordNotFound unless BillingEmailLab.enabled?
      end

      def load_incident
        response.headers["Cache-Control"] = "private, no-store"
        @incident = policy_scope(BillingIncident).includes(billing_email_delivery: :billing_document)
          .find(params[:billing_incident_id])
        authorize @incident, :review?
        @recipient_email = @incident.billing_email_delivery.professional_contact.email_address
      end

      def render_invalid_review
        response.headers["Cache-Control"] = "private, no-store"
        flash.now[:alert] = t("billing_eligibility_reviews.invalid")
        render :new, status: :unprocessable_entity
      end
  end
end
