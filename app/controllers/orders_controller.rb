class OrdersController < ApplicationController
  around_action :without_tenant
  before_action :require_checkout_enabled, :require_verified_email, only: :create
  rate_limit to: 10, within: 3.minutes, only: :create, with: -> { redirect_to carts_path, alert: t("flash.rate_limited") }

  def create
    cart = policy_scope(Cart).includes(:shop).find(params[:cart_id])
    authorize cart, :show?
    token = params[:accepted_token]
    progress = session[:order_review]
    unless token.is_a?(String) && progress && progress["cart_id"] == cart.id &&
        progress["digest"] == Digest::SHA256.hexdigest(token) && progress["visited"] == progress["pages"]
      raise OrderSubmission::InvalidConfirmation
    end
    order = ActsAsTenant.with_tenant(cart.shop) do
      OrderSubmission.call(actor: Current.user, accepted_token: token)
    end
    redirect_to order_path(order), notice: t("checkout.submitted")
  rescue OrderSubmission::Changed
    redirect_to new_cart_checkout_path(cart), alert: t("checkout.changed")
  rescue OrderSubmission::FiscalPriceUnreconstructible => error
    alert = t("checkout.fiscal_price_unreconstructible",
      announced: Money.new(error.announced_cents, "EUR").format,
      reconstructed: Money.new(error.reconstructed_cents, "EUR").format,
      difference: Money.new(error.difference_cents, "EUR").format)
    redirect_to new_cart_checkout_path(cart), alert:
  rescue OrderSubmission::FiscalDataUnavailable
    redirect_to new_cart_checkout_path(cart), alert: t("checkout.fiscal_data_unavailable")
  rescue OrderSubmission::Unavailable
    redirect_to new_cart_checkout_path(cart), alert: t("checkout.unavailable")
  rescue OrderSubmission::InvalidConfirmation
    redirect_to new_cart_checkout_path(cart), alert: t("checkout.invalid_confirmation")
  end

  def index
    @pagy, @orders = pagy(:offset, policy_scope(Order).includes(:shop).order(created_at: :desc, id: :desc))
  end

  def show
    @order = policy_scope(Order).includes(:shop).find(params[:id])
    authorize @order
    @items_pagy, @items = pagy(:offset, @order.order_items.order(:id), page_key: "items_page")
    @events_pagy, @events = pagy(:offset, @order.order_events.includes(:order_fulfillment_proposal, order_price_proposal: :order_item).order(created_at: :desc, id: :desc), page_key: "events_page")
    @pending_cancellation = @order.order_cancellation_requests.find_by(status: "pending")
    @pending_price_proposal = @order.order_price_proposals.includes(:order_item).find_by(status: "pending")
    @pending_fulfillment_proposal = @order.order_fulfillment_proposals.find_by(status: "pending")
    if BillingB2cCustomerDocuments.available?(:invoice)
      ActsAsTenant.with_tenant(@order.shop) do
        invoice = BillingDocument.select(:id).find_by(shop_id: @order.shop_id, b2c_order_id: @order.id, kind: "invoice")
        @b2c_invoice_available = invoice.present?
        if invoice && BillingB2cCustomerDocuments.available?(:credit)
          credits = BillingDocument.select(:id, :number)
            .where(shop_id: @order.shop_id, original_invoice_id: invoice.id, kind: "credit")
            .order(:id)
          @b2c_credits_pagy, @b2c_credits = pagy(:offset, credits, page_key: "b2c_credits_page")
          @b2c_credits = @b2c_credits.to_a
        end
      end
    end
  end

  private
    def require_checkout_enabled
      head :not_found unless Rails.configuration.x.order_checkout_enabled
    end

    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end
end
