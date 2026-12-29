module Seller
  class DashboardsController < BaseController
    around_action :with_dashboard_shop

    def show
      authorize @shop, :show?, policy_class: SellerDashboardPolicy
      response.headers["Cache-Control"] = "private, no-store"
      @access = Current.shop_access
      @open_shop = @shop.closed_at.nil?

      if @access.allows?("orders")
        orders = policy_scope(Order, policy_scope_class: SellerOrderPolicy::Scope).where(shop_id: @shop.id)
        order_counts = orders.where(status: %w[submitted preparing ready]).group(:status).count
        @submitted_orders = order_counts.fetch("submitted", 0)
        @preparing_orders = order_counts.fetch("preparing", 0)
        @ready_orders = order_counts.fetch("ready", 0)
        @recent_orders_pagy, @recent_orders = pagy(:offset, orders.includes(:user).order(created_at: :desc, id: :desc),
          limit: 4, client_limit: false, page_key: "orders_page")
      end

      if @open_shop && @access.allows?("stock")
        inventories = ProductInventory.where(shop_id: @shop.id,
          product_id: policy_scope(Product).where(shop_id: @shop.id).select(:id))
        available = "on_hand_quantity - reserved_quantity - allocated_quantity"
        @out_of_stock = inventories.where("#{available} = 0").count
        @low_stock = inventories.where("#{available} > 0 AND low_stock_threshold IS NOT NULL AND #{available} <= low_stock_threshold").count
        alerts = inventories.where("#{available} = 0 OR (#{available} > 0 AND low_stock_threshold IS NOT NULL AND #{available} <= low_stock_threshold)")
          .joins(:product).includes(:product).order("products.name ASC", id: :asc)
        @stock_alerts_pagy, @stock_alerts = pagy(:offset, alerts, limit: 4, client_limit: false, page_key: "stock_page")
        if @access.allows?("catalog")
          @price_rules = ProductPriceRule.active.where(shop_id: @shop.id, product_id: @stock_alerts.map(&:product_id))
            .order(:product_id, :customer_type, :minimum_quantity, :id).group_by(&:product_id)
        end
      end

      if @open_shop && @access.owner? && Current.user.seller?
        @group_requests = policy_scope(GroupRequest).where(shop_id: @shop.id, status: "pending").count
      end

      if @open_shop && @access.allows?("professional_customers")
        @unarchived_professional_customers = policy_scope(ProfessionalCustomer).available.where(shop_id: @shop.id).count
      end

      if @access.allows?("invoice_drafts")
        @preparing_drafts = policy_scope(InvoiceDraft).where(shop_id: @shop.id, status: "preparing").count
      end

      if @access.allows?("messaging")
        @unread_messages = policy_scope(PersonalNotification).unread.where(kind: "message")
          .joins(message_notification: { message: :conversation })
          .where(conversations: { shop_id: @shop.id, scope_kind: "shop" })
          .count
      end
    end

    private
      def with_dashboard_shop
        shop = Current.shop_access.shop
        User.transaction do
          ShopSelection.lock_current_context!(user: Current.user)
          shop.lock!
          access = ShopAccess.for(user: Current.user, shop:)
          raise ActiveRecord::RecordNotFound unless seller_route_allowed?(access)

          Current.shop_access = access
          @shop = shop
          ActsAsTenant.with_tenant(shop) { yield }
        end
      end
  end
end
