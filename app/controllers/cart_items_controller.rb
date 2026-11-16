class CartItemsController < ApplicationController
  around_action :without_tenant

  def create
    product = policy_scope(Product, policy_scope_class: PublicProductPolicy::Scope).includes(:shop).find(params[:product_id])
    Current.user.with_lock do
      product.shop.with_lock do
        ActsAsTenant.with_tenant(product.shop) do
          product.lock!
          cart = Cart.find_or_initialize_by(user: Current.user)
          item = cart.cart_items.find_or_initialize_by(product: product)
          item.shop = product.shop
          begin
            quantity = ExactQuantity.parse(item_params[:quantity])
            item.quantity = quantity.positive? ? item.quantity.to_d + quantity : nil
          rescue ExactQuantity::Invalid
            item.quantity = nil
          end
          authorize item
          if product.sellable? && item.valid?
            cart.save! if cart.new_record?
            item.save!
            redirect_to cart_path(cart), notice: t("cart.saved")
          else
            redirect_to catalog_product_path(product), alert: t("cart.invalid_item")
          end
        end
      end
    end
  end

  def update
    Current.user.with_lock do
      cart = policy_scope(Cart).find(params[:cart_id])
      ActsAsTenant.with_tenant(cart.shop) do
        item = policy_scope(CartItem).where(cart: cart).find(params[:id])
        authorize item
        if item.update(item_params)
          redirect_to cart_path(cart), notice: t("cart.saved")
        else
          redirect_to cart_path(cart), alert: t("cart.invalid_item")
        end
      end
    end
  end

  def destroy
    Current.user.with_lock do
      cart = policy_scope(Cart).find(params[:cart_id])
      ActsAsTenant.with_tenant(cart.shop) do
        item = policy_scope(CartItem).where(cart: cart).find(params[:id])
        authorize item
        item.destroy!
        redirect_to cart_path(cart), notice: t("cart.removed")
      end
    end
  end

  private
    def item_params
      params.require(:cart_item).permit(:quantity)
    end

    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end
end
