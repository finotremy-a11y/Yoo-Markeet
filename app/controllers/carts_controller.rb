class CartsController < ApplicationController
  around_action :without_tenant

  def index
    @pagy, @carts = pagy(:offset, policy_scope(Cart).includes(:shop).order(updated_at: :desc, id: :desc))
  end

  def show
    @cart = policy_scope(Cart).includes(:shop).find(params[:id])
    authorize @cart
    ActsAsTenant.with_tenant(@cart.shop) do
      @pagy, @items = pagy(:offset, policy_scope(CartItem).where(cart: @cart).includes(:product).order(:id))
      @estimate = CartEstimate.call(cart: @cart, actor: Current.user,
        items: policy_scope(CartItem).where(cart: @cart), visible_ids: @items.map(&:id))
    end
  end

  private
    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end
end
