module PrivateSellerExport
  extend ActiveSupport::Concern

  included do
    around_action :with_locked_export_shop
    rescue_from SellerExportAdmissionWorkflow::Saturated, with: :render_export_saturation
    rescue_from SellerExportAdmissionWorkflow::InvalidRequest, with: :render_invalid_async_export
    rescue_from SellerExportAdmissionWorkflow::Disabled, SellerExportRequestWorkflow::Unavailable, with: :render_unavailable_async_export
  end

  private
    def with_locked_export_shop
      shop = Current.shop_access.shop
      ActsAsTenant.with_tenant(shop) do
        if action_name == "create" && SellerExportRequestWorkflow.enabled?(seller_export_domain)
          # Admission owns its transaction; the outer request still holds the session context guard.
          @shop = shop
          next yield
        end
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

    def request_asynchronous_export!(domain, **attributes)
      raise SellerExportAdmissionWorkflow::Disabled unless SellerExportRequestWorkflow.enabled?(domain)

      admission = SellerExportAdmissionWorkflow.request!(shop: @shop, actor: Current.user, domain: domain,
        format: params.fetch(:export_format, "csv"), **attributes)
      redirect_to seller_export_request_path(admission), status: :see_other
    end

    def render_export_saturation
      render plain: t("seller_export_request.saturated"), status: :too_many_requests
    end

    def render_invalid_async_export
      render plain: t("seller_export_request.invalid"), status: :unprocessable_entity
    end

    def render_unavailable_async_export
      head :not_found
    end

    def send_private_export(data, basename:, format:)
      response.headers["X-Content-Type-Options"] = "nosniff"
      type = format == "pdf" ? "application/pdf" : "text/csv; charset=utf-8"
      send_data data, filename: "#{basename}.#{format}", type: type, disposition: "attachment"
    end
end
