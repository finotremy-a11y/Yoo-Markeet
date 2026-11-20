module Seller
  # Stock screens reachable with the `stock` permission alone (bloc 13): levels, thresholds and movements,
  # never the product sheet, prices or media.
  class ProductInventoriesController < BaseController
    include SellerStockScreen

    around_action :with_locked_seller_shop

    def index
      @pagy, @products = pagy(:offset, policy_scope(Product).includes(:inventory).order(:name, :id))
    end

    def show
      @product = policy_scope(Product).find(params[:product_id])
      authorize @product, :manage_stock?
      load_stock_screen
    end

    def update
      @product = policy_scope(Product).find(params[:product_id])
      authorize @product, :manage_stock?
      ProductInventory.configure_threshold!(product: @product, threshold: inventory_params[:low_stock_threshold], actor: Current.user)
      redirect_to stock_return_path(@product), notice: t("flash.inventory.updated")
    rescue ArgumentError, ActiveRecord::RecordInvalid
      redirect_to stock_return_path(@product), alert: t("flash.inventory.invalid")
    end

    private

      def inventory_params
        params.require(:product_inventory).permit(:low_stock_threshold)
      end
  end
end
