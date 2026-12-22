module Seller
  class BillingSyntheticExportsController < BaseController
    before_action :require_export
    rate_limit to: 5, within: 1.hour, only: :create, by: -> { Current.user.id },
      with: -> { render plain: I18n.t("seller_billing_synthetic_export.rate_limited"), status: :too_many_requests }

    rescue_from SellerBillingSyntheticExport::Invalid, with: :render_invalid
    rescue_from SellerBillingSyntheticExport::Unavailable, with: :render_unavailable

    def create
      shop = Current.shop_access.shop
      authorize shop, :create?, policy_class: SellerBillingSyntheticExportPolicy
      ActsAsTenant.with_tenant(shop) do
        SellerBillingSyntheticExport.generate!(shop:, actor: Current.user, from: params[:from], to: params[:to]) do |data|
          response.headers["Cache-Control"] = "private, no-store"
          response.headers["X-Content-Type-Options"] = "nosniff"
          send_data data, filename: "export-synthetique-TEST.json", type: "application/json", disposition: "attachment"
        end
      end
    end

    private
      def require_export
        SellerBillingSyntheticExport.require_enabled!
      end

      def render_invalid
        render plain: t("seller_billing_synthetic_export.invalid"), status: :unprocessable_entity
      end

      def render_unavailable
        head :not_found
      end
  end
end
