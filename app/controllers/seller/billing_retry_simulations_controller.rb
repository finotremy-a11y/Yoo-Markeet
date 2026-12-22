module Seller
  class BillingRetrySimulationsController < BillingRequestsController
    before_action :load_incident
    rescue_from BillingEmailLab::Invalid, with: :render_invalid_simulation
    rescue_from BillingIncident::Unavailable, BillingEmailLab::Unavailable, with: :render_billing_disabled

    def new
      @request_key = SecureRandom.uuid
      @recipient_digest = Digest::SHA256.hexdigest(@recipient_email)
      incident = BillingIncident.where(billing_email_delivery_id: @delivery.id, kind: "eligibility_expired").order(:id).last
      decision = incident && BillingEligibilityDecision.where(billing_incident_id: incident.id).order(decided_at: :desc, id: :desc).first
      @eligibility = decision ? decision.billing_eligibility_review.declaration : @delivery.eligibility
      response.headers["Cache-Control"] = "private, no-store"
    end

    def create
      input = params.require(:billing_retry_simulation)
      validate_parameter_keys!(input, %w[request_key recipient_digest recipient_confirmed eligibility])
      values = input[:eligibility]
      validate_parameter_keys!(values, BillingEmailLab::ELIGIBILITY_FIELDS)
      raise ActionController::BadRequest unless values.values.all? { |value| value.is_a?(String) } &&
        %w[request_key recipient_digest recipient_confirmed].all? { |key| input[key].is_a?(String) }

      @request_key = input[:request_key]
      @recipient_digest = input[:recipient_digest]
      @eligibility = values.permit(*BillingEmailLab::ELIGIBILITY_FIELDS).to_h
      eligibility = @eligibility.dup
      %w[issuer_established recipient_established recipient_taxable consent].each do |field|
        eligibility[field] = boolean_parameter!(eligibility.fetch(field))
      end
      BillingExecutionWorkflow.register_retry!(actor: Current.user, predecessor_id: @delivery.id,
        request_key: @request_key, eligibility:, recipient_digest: @recipient_digest,
        recipient_confirmed: boolean_parameter!(input[:recipient_confirmed]))
      redirect_to personal_notifications_path, notice: t("billing_retry_simulations.created")
    end

    private
      def load_incident
        raise ActiveRecord::RecordNotFound unless BillingEmailLab.enabled?

        response.headers["Cache-Control"] = "private, no-store"
        @incident = policy_scope(BillingIncident).includes(billing_email_delivery: :billing_document)
          .find(params[:billing_incident_id])
        authorize @incident, :reconcile?
        @delivery = @incident.billing_email_delivery
        @recipient_email = @delivery.professional_contact.email_address
      end

      def render_invalid_simulation
        response.headers["Cache-Control"] = "private, no-store"
        flash.now[:alert] = t("billing_retry_simulations.invalid")
        render :new, status: :unprocessable_entity
      end
  end
end
