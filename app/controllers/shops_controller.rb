class ShopsController < ApplicationController
  rate_limit to: 5, within: 3.minutes, only: :close, with: -> { redirect_to shop_path, alert: t("flash.rate_limited") }

  def show
    @shop = Current.user.shop
    if @shop
      authorize @shop
      @shop_media = ActsAsTenant.with_tenant(@shop) do
        policy_scope(ShopMedia).where(product_id: nil).order(:id).to_a
      end
    else
      @shop = new_shop
      authorize @shop, :create?
      render :new
    end
  end

  def create
    Current.user.with_lock do
      @shop = new_shop
      authorize @shop
      @shop.assign_attributes(shop_params)
      if @shop.save
        redirect_to shop_path, notice: t("flash.shops.created")
      else
        render :new, status: :unprocessable_entity
      end
    end
  end

  def edit
    @shop = Current.user.shop || raise(ActiveRecord::RecordNotFound)

    authorize @shop
  end

  def update
    @shop = Current.user.shop || raise(ActiveRecord::RecordNotFound)

    authorize @shop
    if @shop.update(shop_params)
      redirect_to shop_path, notice: t("flash.shops.updated")
    else
      render :edit, status: :unprocessable_entity
    end
  end

  def close
    @shop = Current.user.shop || raise(ActiveRecord::RecordNotFound)
    authorize @shop
    result = @shop.close!(actor: Current.user, password: params[:current_password])
    case result
    when :closed
      redirect_to shop_path, notice: t("flash.shops.closed")
    when :invalid_password
      redirect_to shop_path, alert: t("flash.accounts.current_password_invalid")
    when :review_pending
      redirect_to shop_path, alert: t("flash.shops.review_pending")
    when :orders_pending
      redirect_to shop_path, alert: t("flash.shops.orders_pending")
    else
      redirect_to shop_path, alert: t("flash.shops.closure_not_allowed")
    end
  end

  private
    def new_shop
      application = Current.user.seller_application
      Shop.new(user: Current.user, seller_application: application)
    end

    def shop_params
      params.require(:shop).permit(:name, :description, :contact_email, :contact_phone, :address_line_1, :address_line_2, :postal_code, :city)
    end
end
