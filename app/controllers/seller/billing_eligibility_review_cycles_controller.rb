module Seller
  class BillingEligibilityReviewCyclesController < BillingRequestsController
    before_action :load_incident
    rescue_from BillingEmailLab::Invalid, with: :render_invalid_billing_request
    rescue_from BillingIncident::Unavailable, BillingEmailLab::Unavailable, with: :render_billing_disabled

    def create
      incident = BillingRetryEligibility.start_cycle!(actor: Current.user, incident_id: @incident.id)
      redirect_to new_seller_billing_incident_eligibility_review_path(incident)
    end

    private
      def load_incident
        raise ActiveRecord::RecordNotFound unless BillingEmailLab.enabled?

        response.headers["Cache-Control"] = "private, no-store"
        @incident = policy_scope(BillingIncident).includes(billing_email_delivery: :billing_document)
          .find(params[:billing_incident_id])
        authorize @incident, :reconcile?
      end
  end
end
