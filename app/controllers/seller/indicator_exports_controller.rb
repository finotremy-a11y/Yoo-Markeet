module Seller
  class IndicatorExportsController < BaseController
    before_action :require_indicator_export
    rate_limit to: 5, within: 1.hour, only: :create, by: -> { Current.user.id },
      with: -> { render plain: I18n.t("seller_indicator_export.rate_limited"), status: :too_many_requests }

    def create
      shop = Current.shop_access.shop
      authorize shop, :create?, policy_class: SellerIndicatorExportPolicy
      data = SellerIndicatorExport.call(shop:, actor: Current.user)
      response.headers["Cache-Control"] = "private, no-store"
      response.headers["X-Content-Type-Options"] = "nosniff"
      send_data data, filename: "indicateurs.zip", type: "application/zip", disposition: "attachment"
    rescue SellerIndicatorExport::NoIndicators
      render plain: t("seller_indicator_export.empty"), status: :unprocessable_entity
    rescue SellerIndicatorExport::JournalFailure => error
      Rails.logger.error("Indicator export journal failed: #{error.cause&.class&.name || error.class.name}")
      Rails.error.report(error, handled: true, context: { export_domain: "indicators", operation: "journal" })
      render plain: t("seller_indicator_export.unavailable"), status: :service_unavailable
    end

    private
      def require_indicator_export
        response.headers["Cache-Control"] = "private, no-store"
        head :not_found unless Rails.configuration.x.seller_indicator_export_enabled
      end
  end
end
