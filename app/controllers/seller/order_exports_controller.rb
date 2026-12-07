module Seller
  class OrderExportsController < BaseController
    before_action :require_order_export
    include PrivateSellerExport
    rate_limit to: 5, within: 1.hour, only: :create, by: -> { Current.user.id },
      with: -> { render plain: I18n.t("seller_order_export.rate_limited"), status: :too_many_requests }

    rescue_from SellerOrderExportWorkflow::Invalid, with: :render_export_error
    rescue_from ActiveRecord::RecordNotFound, with: :render_not_found

    def new
      authorize @shop, :create?, policy_class: SellerOrderExportPolicy
      @from, @to = SellerOrderExportWorkflow.default_dates
    end

    def create
      authorize @shop, :create?, policy_class: SellerOrderExportPolicy
      if SellerExportRequestWorkflow.enabled?("orders")
        request_asynchronous_export!("orders", from: params[:from], to: params[:to])
        return
      end
      @export = SellerOrderExportWorkflow.create!(shop: @shop, actor: Current.user,
        from: params[:from], to: params[:to], format: params.fetch(:export_format, "csv"))
      render :created
    end

    def show
      authorize @shop, :show?, policy_class: SellerOrderExportPolicy
      SellerExportRequestWorkflow.guard_download!(id: params[:id], domain: "orders", shop: @shop, actor: Current.user)
      data, format = SellerOrderExportWorkflow.download!(id: params[:id], shop: @shop, actor: Current.user, with_format: true)
      send_private_export(data, basename: "commandes", format: format)
    end

    private
      def seller_export_domain
        "orders"
      end

      def require_order_export
        response.headers["Cache-Control"] = "private, no-store"
        head :not_found unless Rails.configuration.x.seller_order_export_enabled
      end

      def render_export_error(error)
        render plain: t("seller_order_export.errors.#{error.code}"), status: :unprocessable_entity
      end

      def render_not_found
        head :not_found
      end
  end
end
