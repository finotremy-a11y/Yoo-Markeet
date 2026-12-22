module Seller
  class BillingDeliveryReconciliationsController < BillingRequestsController
    before_action :require_reconciliation_lab
    before_action :load_incident
    rescue_from BillingDeliveryReconciliationWorkflow::Invalid, with: :render_invalid_reconciliation
    rescue_from BillingIncident::Unavailable, BillingEmailLab::Unavailable, with: :render_billing_disabled

    def new
      @request_key = SecureRandom.uuid
      @values = {}
      response.headers["Cache-Control"] = "private, no-store"
    end

    def create
      input = params.require(:billing_delivery_reconciliation)
      fields = %w[request_key outcome event_id evidence_reference attested]
      validate_parameter_keys!(input, fields)
      raise ActionController::BadRequest unless input.values.all? { |value| value.is_a?(String) }

      @request_key = input[:request_key]
      @values = input.permit(*fields).to_h
      event_id = @values["event_id"].present? ? integer_parameter!(@values["event_id"]) : nil
      decision = BillingDeliveryReconciliationWorkflow.decide!(actor: Current.user, incident_id: @incident.id,
        request_key: @request_key, outcome: @values["outcome"], event_id:,
        evidence_reference: @values["evidence_reference"], attested: boolean_parameter!(@values["attested"]))
      redirect_to personal_notifications_path, notice: t("billing_delivery_reconciliations.#{decision.outcome}")
    end

    private
      def require_reconciliation_lab
        raise ActiveRecord::RecordNotFound unless BillingEmailLab.enabled?
      end

      def load_incident
        @incident = policy_scope(BillingIncident).includes(billing_email_delivery: [ :billing_document, :billing_local_simulation ])
          .find(params[:billing_incident_id])
        authorize @incident, :reconcile?
        @events = @incident.billing_email_delivery.billing_email_delivery_events.order(:id).to_a
      end

      def render_invalid_reconciliation
        response.headers["Cache-Control"] = "private, no-store"
        flash.now[:alert] = t("billing_delivery_reconciliations.invalid")
        render :new, status: :unprocessable_entity
      end
  end
end
