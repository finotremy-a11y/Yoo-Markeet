class OrderPriceProposalDecisionsController < ApplicationController
  around_action :without_tenant
  before_action :require_checkout_enabled, :require_verified_email
  rate_limit to: 10, within: 3.minutes, only: :create, with: -> { redirect_to orders_path, alert: t("flash.rate_limited") }

  def create
    order = policy_scope(Order).includes(:shop).find(params[:order_id])
    authorize order, :show?
    action = { "accept" => "accept_price_change", "deny" => "deny_price_change" }[params[:decision]]
    raise OrderWorkflow::InvalidOperation unless action

    ActsAsTenant.with_tenant(order.shop) do
      OrderWorkflow.call(order_id: order.id, actor: Current.user, action: action,
        idempotency_key: params[:idempotency_key], price_proposal_id: Integer(params[:price_proposal_id], exception: false),
        fiscal_confirmation_digest: params[:fiscal_confirmation_digest])
    end
    redirect_to order_path(order), notice: t("orders.workflow.saved")
  rescue OrderWorkflow::FiscalConfirmationRefreshRequired
    redirect_to order_path(order), alert: t("orders.workflow.fiscal_confirmation_refresh")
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
