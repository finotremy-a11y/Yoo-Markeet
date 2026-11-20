module Seller
  class OrdersController < BaseController
    around_action :with_shop

    def index
      orders = policy_scope(Order, policy_scope_class: SellerOrderPolicy::Scope)
      orders = orders.where(fulfillment_slot_id: params[:slot_id]) if params[:slot_id].present?
      @pagy, @orders = pagy(:offset, orders.includes(:user).order(created_at: :desc, id: :desc))
    end

    def show
      @order = policy_scope(Order, policy_scope_class: SellerOrderPolicy::Scope).includes(:user).find(params[:id])
      authorize @order, policy_class: SellerOrderPolicy
      @items_pagy, @items = pagy(:offset, @order.order_items.order(:id), page_key: "items_page")
      events = @order.order_events
      events = events.where.not(action: %w[mark_paid correct_payment]) unless Current.shop_access.allows?("payments")
      @events_pagy, @events = pagy(:offset, events.includes(:order_fulfillment_proposal, order_price_proposal: :order_item)
        .order(created_at: :desc, id: :desc), page_key: "events_page")
      @pending_cancellation = @order.order_cancellation_requests.find_by(status: "pending")
      @pending_price_proposal = @order.order_price_proposals.includes(:order_item).find_by(status: "pending")
      @pending_fulfillment_proposal = @order.order_fulfillment_proposals.find_by(status: "pending")
      @slots_pagy, @fulfillment_slots = pagy(:offset,
        policy_scope(FulfillmentSlot).includes(:fulfillment_point).where(active: true).order(:starts_at, :id), page_key: "slots_page")
    end

    private
      def with_shop(&block)
        @shop = Current.shop_access&.shop || raise(ActiveRecord::RecordNotFound)
        authorize @shop, :show? if Current.shop_access.owner?
        ActsAsTenant.with_tenant(@shop, &block)
      end
  end
end
