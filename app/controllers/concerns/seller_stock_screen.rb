# Shared by the product sheet and the stock screens of the seller namespace.
module SellerStockScreen
  extend ActiveSupport::Concern

  private
    def load_stock_screen
      @inventory = @product.inventory || @product.build_inventory(shop: @shop)
      movements = @product.inventory ? @product.inventory.stock_movements.order(created_at: :desc, id: :desc) : StockMovement.none
      @movement_pagy, @stock_movements = pagy(:offset, movements)
    end

    # Back to the product sheet when the access covers the catalogue, otherwise to the stock screen.
    def stock_return_path(product)
      Current.shop_access&.allows?(:catalog) ? edit_seller_product_path(product) : seller_product_inventory_path(product)
    end
end
