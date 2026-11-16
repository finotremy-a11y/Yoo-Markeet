module Seller
  class ProductImportsController < ApplicationController
    around_action :with_shop
    rate_limit to: 5, within: 1.hour, only: :create, with: -> { redirect_to seller_products_path, alert: t("flash.products.import_rate_limited") }

    def create
      product = Product.new(shop: @shop)
      authorize product, :create?
      result = ProductCsvImporter.call(file: params[:file], shop: @shop, actor: Current.user)
      redirect_to seller_products_path, notice: t(
        "flash.products.imported", count: result.created_count, unresolved: result.unresolved_count
      )
    rescue ProductCsvImporter::Invalid => error
      Rails.logger.info("Rejected product CSV import for shop #{@shop.id}: #{error.message}")
      redirect_to seller_products_path, alert: t("flash.products.import_invalid")
    end

    private
      def with_shop(&block)
        @shop = Current.user.shop || raise(ActiveRecord::RecordNotFound)
        @shop.with_lock do
          authorize @shop, :update?
          ActsAsTenant.with_tenant(@shop, &block)
        end
      end
  end
end
