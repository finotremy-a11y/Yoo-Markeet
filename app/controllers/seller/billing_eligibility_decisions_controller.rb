module Seller
  class BillingEligibilityDecisionsController < BillingRequestsController
    before_action :require_decision_lab
    before_action :load_review
    rescue_from BillingEligibilityDecisionWorkflow::Invalid, with: :render_invalid_decision
    rescue_from BillingIncident::Unavailable, BillingEmailLab::Unavailable, with: :render_billing_disabled

    def new
      @request_key = SecureRandom.uuid
      @values = {}
      response.headers["Cache-Control"] = "private, no-store"
    end

    def create
      input = params.require(:billing_eligibility_decision)
      fields = %w[request_key outcome evidence_obtained_on accounting_evidence_reference accounting_confirmed_on evidence_expires_on attested recipient_digest]
      validate_parameter_keys!(input, fields)
      raise ActionController::BadRequest unless input.values.all? { |value| value.is_a?(String) }

      @request_key = input[:request_key]
      @values = input.permit(*fields).to_h
      decision = BillingEligibilityDecisionWorkflow.decide!(actor: Current.user, incident_id: @incident.id,
        review_id: @review.id, request_key: @request_key, outcome: @values["outcome"],
        evidence_obtained_on: @values["evidence_obtained_on"],
        accounting_evidence_reference: @values["accounting_evidence_reference"],
        accounting_confirmed_on: @values["accounting_confirmed_on"], evidence_expires_on: @values["evidence_expires_on"],
        attested: boolean_parameter!(@values["attested"]), recipient_digest: @values["recipient_digest"])
      redirect_to personal_notifications_path, notice: t("billing_eligibility_decisions.#{decision.outcome}")
    end

    private
      def require_decision_lab
        raise ActiveRecord::RecordNotFound unless BillingEmailLab.enabled?
      end

      def load_review
        response.headers["Cache-Control"] = "private, no-store"
        @incident = policy_scope(BillingIncident).includes(billing_email_delivery: :billing_document)
          .find(params[:billing_incident_id])
        authorize @incident, :review?
        @review = BillingEligibilityReview.find_by!(id: params[:eligibility_review_id], billing_incident_id: @incident.id)
        @recipient_email = @incident.billing_email_delivery.professional_contact.email_address
      end

      def render_invalid_decision
        response.headers["Cache-Control"] = "private, no-store"
        flash.now[:alert] = t("billing_eligibility_decisions.invalid")
        render :new, status: :unprocessable_entity
      end
  end
end
