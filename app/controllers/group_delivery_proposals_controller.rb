class GroupDeliveryProposalsController < ApplicationController
  around_action :with_delivery_tenant
  before_action :require_checkout_enabled, :require_verified_email
  rate_limit to: 20, within: 3.minutes, only: :create, with: -> { redirect_to groups_path, alert: t("flash.rate_limited") }

  def create
    authorize @delivery, :propose?
    values = params.require(:group_delivery_proposal).permit(:target_slot_id, :final_at, :reason, :idempotency_key)
    GroupDeliveryWorkflow.propose!(actor: Current.user, delivery: @delivery,
      target_slot_id: values[:target_slot_id], final_at: final_time(values[:final_at]),
      reason: values[:reason], idempotency_key: values[:idempotency_key])
    redirect_to group_delivery_path(@delivery), notice: t("group_deliveries.proposed")
  rescue GroupDeliveryWorkflow::Changed
    redirect_to group_delivery_path(@delivery), alert: t("group_deliveries.changed")
  rescue GroupDeliveryWorkflow::InvalidAction, ActiveRecord::RecordInvalid
    redirect_to group_delivery_path(@delivery), alert: t("group_deliveries.unavailable")
  end

  def destroy
    authorize @delivery, :withdraw?
    proposal = @delivery.group_delivery_proposals.find(params[:id])
    GroupDeliveryWorkflow.withdraw!(actor: Current.user, proposal: proposal)
    redirect_to group_delivery_path(@delivery), notice: t("group_deliveries.withdrawn")
  rescue GroupDeliveryWorkflow::Changed
    redirect_to group_delivery_path(@delivery), alert: t("group_deliveries.changed")
  rescue GroupDeliveryWorkflow::InvalidAction, ActiveRecord::RecordInvalid
    redirect_to group_delivery_path(@delivery), alert: t("group_deliveries.unavailable")
  end

  private
    def require_checkout_enabled
      head :not_found unless Rails.configuration.x.order_checkout_enabled
    end

    def with_delivery_tenant
      @delivery = ActsAsTenant.without_tenant { policy_scope(GroupDelivery).includes(:shop).find(params[:group_delivery_id]) }
      ActsAsTenant.with_tenant(@delivery.shop) { yield }
    end

    def final_time(value)
      FulfillmentLocalTime.parse(value).iso8601(6)
    rescue ArgumentError
      raise GroupDeliveryWorkflow::InvalidAction
    end
end
