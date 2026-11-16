class OrderFulfillmentProposalDecisionsController < ApplicationController
  around_action :without_tenant
  before_action :require_checkout_enabled, :require_verified_email
  rate_limit to: 10, within: 3.minutes, only: :create, with: -> { redirect_to orders_path, alert: t("flash.rate_limited") }

  def create
    order = policy_scope(Order).includes(:shop).find(params[:order_id])
    authorize order, :show?
    action = { "accept" => "accept_fulfillment_change", "deny" => "deny_fulfillment_change" }[params[:decision]]
    raise OrderWorkflow::InvalidOperation unless action

    ActsAsTenant.with_tenant(order.shop) do
      OrderWorkflow.call(order_id: order.id, actor: Current.user, action: action,
        idempotency_key: params[:idempotency_key],
        fulfillment_proposal_id: Integer(params[:fulfillment_proposal_id], exception: false))
    end
    redirect_to order_path(order), notice: t("orders.workflow.saved")
  rescue OrderFulfillmentChange::ModeChangeAfterDispatch
    redirect_to order_path(order), alert: t("fulfillment.mode_change_after_dispatch")
  rescue OrderWorkflow::InvalidOperation, OrderWorkflow::InvalidTransition
    redirect_to order_path(order), alert: t("orders.workflow.invalid")
  end

  private
    def require_checkout_enabled
      head :not_found unless Rails.configuration.x.order_checkout_enabled
    end

    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end
end
