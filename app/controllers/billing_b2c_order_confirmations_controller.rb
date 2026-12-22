class BillingB2cOrderConfirmationsController < ApplicationController
  around_action :without_tenant
  before_action :require_test_confirmation
  rescue_from BillingDocumentFileArchive::InvalidFile, BillingDocumentFileArchive::IntegrityError,
    with: :render_confirmation_unavailable

  def show
    order = policy_scope(Order).includes(:shop).find(params[:order_id])
    authorize order
    ActsAsTenant.with_tenant(order.shop) do
      Order.transaction do
        OrderActorLock.call(actor: Current.user)
        BillingIsolatedSchemaGuard.verify!
        pundit_reset!
        order = policy_scope(Order).lock("FOR SHARE").find(order.id)
        authorize order
        file = BillingB2cOrderConfirmation.find_by!(order:)
        response.headers["Cache-Control"] = "private, no-store"
        send_data file.verified_bytes!, type: "application/pdf", disposition: "attachment",
          filename: "commande-TEST-#{order.id}.pdf"
      end
    end
  end

  private
    def require_test_confirmation
      head :not_found unless BillingB2cCheckoutContext.available?
    end

    def render_confirmation_unavailable
      render plain: t("invoicing.billing_storage_unavailable"), status: :service_unavailable
    end

    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end
end
