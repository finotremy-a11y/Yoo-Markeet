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
      if BillingB2cHandoverAccess.available? && Current.session.selected_shop_id == @shop.id &&
          Current.shop_access.allows?("deliveries") &&
          @order.anonymized_at.nil? && @order.professional_customer_id.nil?
        @b2c_handover_available = true
        @b2c_handover = BillingB2cHandover.active_for!(actor: Current.user, order_id: @order.id)
        @b2c_handover_tip = BillingB2cHandoverEvent.where(order_id: @order.id).order(id: :desc).first
        @b2c_handover_billed = BillingDocument.where(shop_id: @shop.id, b2c_order_id: @order.id, kind: "invoice").exists?
      end
      if Rails.env.test? && ENV[BillingB2cFollowupGuard::FLAG] == "1" && Current.shop_access.owner?
        begin
          BillingB2cFollowupGuard.verify!
          @b2c_followup = BillingB2cFollowup.find_by(shop_id: @shop.id, order_id: @order.id)
        rescue BillingB2cFollowupGuard::Unavailable => error
          Rails.logger.warn("B2C follow-up unavailable on order: #{error.class}")
          @b2c_followup_unavailable = true
        end
      end
      if BillingB2cInvoiceWorkflow.available? && Current.shop_access.owner? &&
          Current.session.selected_shop_id == @shop.id && @order.anonymized_at.nil? &&
          @order.professional_customer_id.nil?
        @b2c_invoice_available = true
        @b2c_invoice = BillingDocument.find_by(kind: "invoice", b2c_order_id: @order.id)
        if @b2c_invoice && BillingB2cCreditWorkflow.available?
          @b2c_credit_available = true
          @b2c_credits_pagy, @b2c_credits = pagy(:offset,
            BillingDocument.select(:id, :number).where(kind: "credit", original_invoice_id: @b2c_invoice.id).order(:id),
            page_key: "seller_b2c_credits_page")
        end
      end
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
