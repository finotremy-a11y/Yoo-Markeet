class GroupDeliveryResponsesController < ApplicationController
  around_action :with_order_tenant
  before_action :require_checkout_enabled, :require_verified_email
  rate_limit to: 20, within: 3.minutes, only: :create, with: -> { redirect_to orders_path, alert: t("flash.rate_limited") }

  def create
    authorize @order, :show?
    values = params.require(:group_delivery_response).permit(:proposal_id, :decision)
    raise GroupDeliveryWorkflow::InvalidAction unless %w[accepted denied].include?(values[:decision])

    personal_response = GroupDeliveryResponse.where(order_id: @order.id, buyer_id: Current.user.id)
      .find_by!(group_delivery_proposal_id: values[:proposal_id])
    GroupDeliveryWorkflow.respond!(actor: Current.user, proposal: personal_response.group_delivery_proposal,
      order_id: @order.id, decision: values[:decision])
    redirect_to order_path(@order), notice: t("group_deliveries.response_saved")
  rescue GroupDeliveryWorkflow::Changed
    redirect_to order_path(@order), alert: t("group_deliveries.changed")
  rescue GroupDeliveryWorkflow::InvalidAction, ActiveRecord::RecordInvalid
    redirect_to order_path(@order), alert: t("group_deliveries.response_failed")
  end

  private
    def with_order_tenant
      @order = ActsAsTenant.without_tenant { policy_scope(Order).includes(:shop).find(params[:order_id]) }
      ActsAsTenant.with_tenant(@order.shop) { yield }
    end

    def require_checkout_enabled
      head :not_found unless Rails.configuration.x.order_checkout_enabled
    end
end
