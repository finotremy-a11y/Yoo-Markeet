module Admin
  class OrdersController < ApplicationController
    prepend_before_action :protect_response
    around_action :without_tenant

    def index
      authorize Order, policy_class: AdminOrderPolicy
      orders = policy_scope(Order, policy_scope_class: AdminOrderPolicy::Scope)
      @status = params.fetch(:status, "all")
      unless (Order::STATUSES + [ "all" ]).include?(@status)
        return render plain: t("admin_orders.invalid_filter"), status: :bad_request
      end
      return unless access_reason

      Order.transaction do
        authorize_locked!
        orders = orders.where(status: @status) unless @status == "all"
        @pagy, @orders = pagy(:offset, orders.select(:id, :shop_id, :status, :created_at)
          .order(created_at: :desc, id: :desc))
        @orders = @orders.to_a
        @shops = Shop.where(id: @orders.map(&:shop_id)).select(:id, :name).index_by(&:id)
        PlatformAdminAccessLog.create!(actor: Current.user, subject_type: "OrderPage",
          subject_id: "index", reason: access_reason)
        @orders.each do |order|
          audit!(order)
          audit!(@shops.fetch(order.shop_id))
        end
      end
    rescue ActiveRecord::RecordInvalid, ActiveRecord::StatementInvalid => error
      unavailable(error)
    end

    def show
      orders = policy_scope(Order, policy_scope_class: AdminOrderPolicy::Scope)
      unless access_reason
        authorize Order, :show?, policy_class: AdminOrderPolicy
        return redirect_to admin_orders_path
      end

      Order.transaction do
        authorize_locked!
        @order = orders.select(:id, :shop_id, :status, :created_at, :anonymized_at,
          :subtotal_cents, :fee_cents, :total_cents).lock.find(params[:id])
        authorize @order, policy_class: AdminOrderPolicy
        @shop = Shop.select(:id, :name).find(@order.shop_id)
        items = OrderItem.where(shop_id: @order.shop_id, order_id: @order.id)
          .select(:id, :product_name, :quantity, :unit_code, :unit_price_cents, :line_total_cents, :price_rule).order(:id)
        @items_pagy, @items = pagy(:offset, items)
        @items = @items.to_a
        audit!(@order)
        audit!(@shop)
        @items.each { |item| audit!(item) }
      end
    rescue ActiveRecord::RecordInvalid, ActiveRecord::StatementInvalid => error
      unavailable(error)
    end

    def access
      authorize Order, policy_class: AdminOrderPolicy
      session.delete(:admin_order_access)
      reason = params[:access_reason]
      if reason.is_a?(String) && reason.strip.present? && reason.strip.length <= 500
        session[:admin_order_access] = {
          "reason" => reason.strip, "expires_at" => 10.minutes.from_now.to_i, "session_id" => Current.session.id
        }
        redirect_to admin_orders_path
      else
        redirect_to admin_orders_path, alert: t("admin_orders.reason_required")
      end
    end

    private
      def authorize_locked!
        RetentionHold.authorize!(Current.user, lock: true)
      rescue SecurityError
        raise Pundit::NotAuthorizedError
      end

      def audit!(subject)
        PlatformAdminAccessLog.record_access!(actor: Current.user, subject:, reason: access_reason)
      end

      def access_reason
        access = session[:admin_order_access]
        return unless access && access["expires_at"].to_i > Time.current.to_i && access["session_id"] == Current.session&.id

        access["reason"]
      end

      def unavailable(error)
        Rails.logger.error("Administrative order access failed: #{error.class}")
        render plain: t("admin_orders.unavailable"), status: :service_unavailable
      end

      def protect_response
        response.headers["Cache-Control"] = "private, no-store"
        response.headers["Referrer-Policy"] = "no-referrer"
      end

      def without_tenant(&block)
        ActsAsTenant.without_tenant(&block)
      end
  end
end
