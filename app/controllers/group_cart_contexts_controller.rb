class GroupCartContextsController < ApplicationController
  around_action :with_cart_tenant
  before_action :require_checkout_enabled, :require_verified_email
  rate_limit to: 20, within: 3.minutes, only: :update, with: -> { redirect_to carts_path, alert: t("flash.rate_limited") }

  def edit
    authorize @cart, :update?
    response.headers["Cache-Control"] = "no-store"
    offers = WeeklyOffer.where(status: "published").where("orders_close_at > ?", Time.current).select(:id)
    memberships = GroupMembership.active.where(user_id: Current.user.id).select(:group_id)
    groups = Group.where(id: memberships, status: "active").select(:id)
    deliveries = policy_scope(GroupDelivery).where(shop_id: @cart.shop_id, status: "confirmed", weekly_offer_id: offers)
      .where(group_id: groups)
      .where.not(current_version_id: nil).includes(:group, :weekly_offer, :current_version)
    @pagy, @deliveries = pagy(:offset, deliveries.order(id: :desc))
  end

  def update
    authorize @cart, :update?
    value = params.require(:group_context).permit(:group_delivery_id).fetch(:group_delivery_id)
    unless value.is_a?(String) && (value.empty? || value.match?(/\A[1-9]\d*\z/))
      raise GroupDeliveryWorkflow::InvalidAction
    end

    GroupCartContext.update!(cart: @cart, actor: Current.user, delivery_id: value.empty? ? nil : Integer(value, exception: false))
    redirect_to edit_cart_group_context_path(@cart), notice: t("group_deliveries.cart_saved")
  rescue GroupDeliveryWorkflow::Changed
    redirect_to edit_cart_group_context_path(@cart), alert: t("group_deliveries.changed")
  rescue GroupDeliveryWorkflow::InvalidAction, OrderSubmission::Unavailable, OrderSubmission::InvalidConfirmation,
      ActiveRecord::RecordInvalid, KeyError
    redirect_to edit_cart_group_context_path(@cart), alert: t("group_deliveries.cart_failed")
  end

  private
    def with_cart_tenant
      @cart = ActsAsTenant.without_tenant { policy_scope(Cart).includes(:shop).find(params[:cart_id]) }
      ActsAsTenant.with_tenant(@cart.shop) { yield }
    end

    def require_checkout_enabled
      head :not_found unless Rails.configuration.x.order_checkout_enabled
    end
end
