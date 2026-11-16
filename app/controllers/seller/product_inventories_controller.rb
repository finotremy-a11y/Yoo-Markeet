module Seller
  class ProductInventoriesController < ApplicationController
    around_action :with_shop

    def update
      @product = policy_scope(Product).find(params[:product_id])
      authorize @product, :update?
      ProductInventory.configure_threshold!(product: @product, threshold: inventory_params[:low_stock_threshold], actor: Current.user)
      redirect_to edit_seller_product_path(@product), notice: t("flash.inventory.updated")
    rescue ArgumentError, ActiveRecord::RecordInvalid
      redirect_to edit_seller_product_path(@product), alert: t("flash.inventory.invalid")
    end

    private
      def with_shop(&block)
        @shop = Current.user.shop || raise(ActiveRecord::RecordNotFound)
        @shop.with_lock do
          authorize @shop, :update?
          ActsAsTenant.with_tenant(@shop, &block)
        end
      end

      def inventory_params
        params.require(:product_inventory).permit(:low_stock_threshold)
      end
  end
end
