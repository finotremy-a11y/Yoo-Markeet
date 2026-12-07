module Seller
  class ExportRequestsController < BaseController
    include PrivateSellerExport
    prepend_before_action :prevent_export_request_cache
    rate_limit to: 30, within: 1.minute, by: -> { Current.user.id },
      with: -> { render plain: I18n.t("seller_export_request.rate_limited"), status: :too_many_requests }
    rescue_from ActiveRecord::RecordNotFound, with: :render_unavailable_async_export

    def show
      @status = SellerExportRequestWorkflow.read!(id: params[:id], shop: @shop, actor: Current.user) do |domain|
        policy = domain == "orders" ? SellerOrderExportPolicy : SellerProfessionalCustomerExportPolicy
        authorize @shop, :show?, policy_class: policy
      end
    end

    private
      def prevent_export_request_cache
        response.headers["Cache-Control"] = "private, no-store"
        response.headers["X-Content-Type-Options"] = "nosniff"
      end
  end
end
