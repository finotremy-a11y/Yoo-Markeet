module Seller
  class StockMovementsController < BaseController
    include SellerStockScreen

    around_action :with_locked_seller_shop

    def create
      @product = policy_scope(Product).find(params[:product_id])
      authorize @product, :manage_stock?
      ProductInventory.adjust!(
        product: @product, quantity: movement_params[:quantity],
        movement_type: movement_params[:movement_type], reason: movement_params[:reason],
        actor: Current.user
      )
      redirect_to stock_return_path(@product), notice: t("flash.inventory.movement_created")
    rescue ArgumentError, ActiveRecord::RecordInvalid
      redirect_to stock_return_path(@product), alert: t("flash.inventory.invalid")
    end

    private

      def movement_params
        params.require(:stock_movement).permit(:quantity, :movement_type, :reason)
      end
  end
end
