module Catalog
  class ProductReportsController < ApplicationController
    around_action :without_tenant
    rate_limit to: 5, within: 1.hour, only: :create, with: -> { redirect_to catalog_products_path, alert: t("flash.rate_limited") }

    def create
      product = policy_scope(Product, policy_scope_class: PublicProductPolicy::Scope).includes(:shop).find(params[:product_id])
      ActsAsTenant.with_tenant(product.shop) do
        Current.user.with_lock do
          report = ProductReport.new(shop: product.shop, product: product, reporter: Current.user,
            category: params[:category], reason: params[:reason].to_s.strip)
          authorize report
          if report.save
            redirect_to catalog_product_path(product), notice: t("reports.received")
          else
            redirect_to catalog_product_path(product), alert: t("reports.invalid")
          end
        end
      end
    end

    private
      def without_tenant(&block)
        ActsAsTenant.without_tenant(&block)
      end
  end
end
