class OrderCancellationRequestsController < ApplicationController
  around_action :without_tenant
  before_action :require_checkout_enabled, :require_verified_email
  rate_limit to: 10, within: 3.minutes, only: :create, with: -> { redirect_to orders_path, alert: t("flash.rate_limited") }

  def create
    order = policy_scope(Order).includes(:shop).find(params[:order_id])
    authorize order, :show?
    ActsAsTenant.with_tenant(order.shop) do
      OrderWorkflow.call(order_id: order.id, actor: Current.user, action: "request_cancellation",
        idempotency_key: params[:idempotency_key])
    end
    redirect_to order_path(order), notice: t("orders.workflow.saved")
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
