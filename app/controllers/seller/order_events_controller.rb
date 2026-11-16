module Seller
  class OrderEventsController < ApplicationController
    around_action :with_shop
    before_action :require_checkout_enabled
    rate_limit to: 30, within: 3.minutes, only: :create, with: -> { redirect_to seller_orders_path, alert: t("flash.rate_limited") }

    def create
      order = policy_scope(Order, policy_scope_class: SellerOrderPolicy::Scope).find(params[:order_id])
      authorize order, :show?, policy_class: SellerOrderPolicy
      values = event_params
      attributes = {
        order_id: order.id, actor: Current.user, action: values[:action],
        idempotency_key: values[:idempotency_key], reason_code: values[:reason_code].presence,
        reason: values[:reason].presence
      }
      if %w[accept_cancellation deny_cancellation].include?(values[:action])
        attributes[:cancellation_request_id] = Integer(values[:cancellation_request_id], exception: false)
      end
      if values[:action] == "accept"
        summary = order.summary
        attributes[:final_fulfillment] = { "point" => summary.fetch("point"), "slot_id" => summary.fetch("slot_id"), "slot" => summary.fetch("slot") }
        attributes[:final_fulfillment_at] = fulfillment_time(values[:fulfillment_at])
      end
      if values[:action] == "propose_price_change"
        attributes[:order_item_id] = Integer(values[:order_item_id], exception: false)
        attributes[:new_unit_price_cents] = parse_price(values[:new_unit_price])
      end
      if values[:action] == "propose_fulfillment_change"
        attributes[:target_slot_id] = Integer(values[:target_slot_id], exception: false)
        attributes[:final_fulfillment_at] = fulfillment_time(values[:fulfillment_at])
      elsif values[:action] == "withdraw_fulfillment_change"
        attributes[:fulfillment_proposal_id] = Integer(values[:fulfillment_proposal_id], exception: false)
      end
      OrderWorkflow.call(**attributes)
      redirect_to seller_order_path(order), notice: t("orders.workflow.saved")
    rescue OrderFulfillmentChange::ModeChangeAfterDispatch
      redirect_to seller_order_path(order), alert: t("fulfillment.mode_change_after_dispatch")
    rescue OrderWorkflow::InvalidOperation, OrderWorkflow::InvalidTransition
      redirect_to seller_order_path(order), alert: t("orders.workflow.invalid")
    end

    private
      def with_shop(&block)
        @shop = Current.user.shop || raise(ActiveRecord::RecordNotFound)
        authorize @shop, :show?
        ActsAsTenant.with_tenant(@shop, &block)
      end

      def require_checkout_enabled
        head :not_found unless Rails.configuration.x.order_checkout_enabled
      end

      def event_params
        params.require(:order_event).permit(:action, :idempotency_key, :reason_code, :reason, :cancellation_request_id,
          :fulfillment_at, :order_item_id, :new_unit_price, :target_slot_id, :fulfillment_proposal_id)
      end

      def parse_price(value)
        raise OrderWorkflow::InvalidOperation unless value.is_a?(String)

        ProductPricing.parse_price_cents(value)
      rescue ArgumentError
        raise OrderWorkflow::InvalidOperation
      end

      def fulfillment_time(value)
        raise OrderWorkflow::InvalidOperation unless value.is_a?(String) && value.match?(/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(?::\d{2}(?:\.\d{1,6})?)?\z/)

        local = DateTime.iso8601(value)
        zone = Time.find_zone!("Paris")
        raise OrderWorkflow::InvalidOperation unless zone.tzinfo.periods_for_local(local).one?

        zone.local(local.year, local.month, local.day, local.hour, local.min, local.sec + local.sec_fraction).utc.iso8601(6)
      rescue Date::Error
        raise OrderWorkflow::InvalidOperation
      end
  end
end
