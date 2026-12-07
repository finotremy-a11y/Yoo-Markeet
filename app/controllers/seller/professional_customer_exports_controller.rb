module Seller
  class ProfessionalCustomerExportsController < BaseController
    before_action :require_professional_customer_export
    include PrivateSellerExport
    rate_limit to: 5, within: 1.hour, only: :create, by: -> { Current.user.id },
      with: -> { render plain: I18n.t("seller_professional_customer_export.rate_limited"), status: :too_many_requests }

    rescue_from SellerProfessionalCustomerExportWorkflow::Invalid, with: :render_export_error
    rescue_from ActiveRecord::RecordNotFound, with: :render_not_found

    def new
      authorize @shop, :create?, policy_class: SellerProfessionalCustomerExportPolicy
    end

    def create
      authorize @shop, :create?, policy_class: SellerProfessionalCustomerExportPolicy
      if SellerExportRequestWorkflow.enabled?("professional_customers")
        request_asynchronous_export!("professional_customers")
        return
      end
      @export = SellerProfessionalCustomerExportWorkflow.create!(shop: @shop, actor: Current.user,
        format: params.fetch(:export_format, "csv"))
      render :created
    end

    def show
      authorize @shop, :show?, policy_class: SellerProfessionalCustomerExportPolicy
      SellerExportRequestWorkflow.guard_download!(id: params[:id], domain: "professional_customers",
        shop: @shop, actor: Current.user)
      data, format = SellerProfessionalCustomerExportWorkflow.download!(
        id: params[:id], shop: @shop, actor: Current.user, with_format: true)
      send_private_export(data, basename: "clients-professionnels", format: format)
    end

    private
      def seller_export_domain
        "professional_customers"
      end

      def require_professional_customer_export
        response.headers["Cache-Control"] = "private, no-store"
        head :not_found unless Rails.configuration.x.seller_professional_customer_export_enabled
      end

      def render_export_error(error)
        render plain: t("seller_professional_customer_export.errors.#{error.code}"), status: :unprocessable_entity
      end

      def render_not_found
        head :not_found
      end
  end
end
