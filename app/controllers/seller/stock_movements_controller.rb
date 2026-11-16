module Seller
  class StockMovementsController < ApplicationController
    around_action :with_shop

    def create
      @product = policy_scope(Product).find(params[:product_id])
      authorize @product, :update?
      ProductInventory.adjust!(
        product: @product, quantity: movement_params[:quantity],
        movement_type: movement_params[:movement_type], reason: movement_params[:reason],
        actor: Current.user
      )
      redirect_to edit_seller_product_path(@product), notice: t("flash.inventory.movement_created")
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

      def movement_params
        params.require(:stock_movement).permit(:quantity, :movement_type, :reason)
      end
  end
end
