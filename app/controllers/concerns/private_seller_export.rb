module PrivateSellerExport
  extend ActiveSupport::Concern

  included do
    around_action :with_locked_export_shop
  end

  private
    def with_locked_export_shop
      shop = Current.shop_access.shop
      ActsAsTenant.with_tenant(shop) do
        User.transaction do
          ShopSelection.lock_current_context!(user: Current.user)
          shop.lock!
          access = ShopAccess.for(user: Current.user, shop: shop)
          raise ActiveRecord::RecordNotFound unless seller_route_allowed?(access)

          Current.shop_access = access
          @shop = shop
          yield
        end
      end
    end

    def send_private_export(data, basename:, format:)
      response.headers["X-Content-Type-Options"] = "nosniff"
      type = format == "pdf" ? "application/pdf" : "text/csv; charset=utf-8"
      send_data data, filename: "#{basename}.#{format}", type: type, disposition: "attachment"
    end
end
