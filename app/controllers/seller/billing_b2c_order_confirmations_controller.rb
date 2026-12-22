module Seller
  class BillingB2cOrderConfirmationsController < BaseController
    before_action :require_test_confirmation
    rescue_from BillingDocumentFileArchive::InvalidFile, BillingDocumentFileArchive::IntegrityError,
      with: :render_confirmation_unavailable

    def show
      with_locked_seller_shop do
        BillingIsolatedSchemaGuard.verify!
        order = policy_scope(Order, policy_scope_class: SellerOrderPolicy::Scope).lock("FOR SHARE").find(params[:order_id])
        authorize order, :show?, policy_class: SellerOrderPolicy
        file = BillingB2cOrderConfirmation.find_by!(order:)
        response.headers["Cache-Control"] = "private, no-store"
        send_data file.verified_bytes!, type: "application/pdf", disposition: "attachment",
          filename: "commande-TEST-#{order.id}.pdf"
      end
    end

    private
      def require_test_confirmation
        head :not_found unless BillingB2cCheckoutContext.available?
      end

      def render_confirmation_unavailable
        render plain: t("invoicing.billing_storage_unavailable"), status: :service_unavailable
      end
  end
end
