class CheckoutsController < ApplicationController
  around_action :without_tenant
  before_action :require_checkout_enabled
  before_action :require_verified_email
  before_action :load_cart

  def new
    @b2c_checkout_test = BillingB2cCheckoutContext.available?
    ActsAsTenant.with_tenant(@cart.shop) do
      slots = policy_scope(FulfillmentSlot, policy_scope_class: AvailableFulfillmentSlotPolicy::Scope)
        .includes(:fulfillment_point).order(:starts_at, :id)
      if @cart.group_delivery_id
        GroupCartContext.snapshot!(@cart, Current.user)
        slots = slots.where(id: @cart.group_delivery.current_version.fulfillment_slot_id)
      end
      @pagy, @slots = pagy(:offset, slots)
    end
  rescue OrderSubmission::Unavailable
    redirect_to edit_cart_group_context_path(@cart), alert: t("checkout.unavailable")
  end

  def create
    response.headers["Cache-Control"] = "no-store"
    ActsAsTenant.with_tenant(@cart.shop) do
      @preview = if params[:review_token].present?
        OrderSubmission.review!(actor: Current.user, cart_id: @cart.id, slot_id: params[:slot_id], token: params[:review_token])
      else
        context = params[:b2c_document_context]
        if context
          raise ActionController::BadRequest unless context.is_a?(ActionController::Parameters) &&
            (context.keys - BillingB2cCheckoutContext::VALUES.keys).empty?

          context = context.permit(*BillingB2cCheckoutContext::VALUES.keys).to_h
        end
        OrderSubmission.prepare!(actor: Current.user, cart_id: @cart.id, slot_id: params[:slot_id], b2c_context: context)
      end
    end
    items = @preview.fetch(:summary).fetch("items")
    page = params[:page].presence || "1"
    limit = Pagy::OPTIONS.fetch(:limit)
    unless page.is_a?(String) && page.match?(/\A[1-9]\d{0,6}\z/) && page.to_i <= (items.size + limit - 1) / limit
      raise OrderSubmission::InvalidConfirmation
    end
    @items_pagy, @items = pagy(:offset, items, limit: limit, client_limit: false)
    digest = Digest::SHA256.hexdigest(@preview.fetch(:token))
    progress = session[:order_review]
    if params[:review_token].present?
      raise OrderSubmission::InvalidConfirmation unless progress && progress["digest"] == digest &&
        progress["cart_id"] == @cart.id && progress["pages"] == @items_pagy.pages &&
        @items_pagy.page <= progress["visited"] + 1
    else
      raise OrderSubmission::InvalidConfirmation unless @items_pagy.page == 1
      progress = { "digest" => digest, "cart_id" => @cart.id, "pages" => @items_pagy.pages, "visited" => 0 }
    end
    progress["visited"] = [ progress["visited"], @items_pagy.page ].max
    session[:order_review] = progress
    @review_complete = progress["visited"] == progress["pages"]
  rescue OrderSubmission::FiscalPriceUnreconstructible => error
    alert = t("checkout.fiscal_price_unreconstructible",
      announced: Money.new(error.announced_cents, "EUR").format,
      reconstructed: Money.new(error.reconstructed_cents, "EUR").format,
      difference: Money.new(error.difference_cents, "EUR").format)
    redirect_to new_cart_checkout_path(@cart), alert:
  rescue OrderSubmission::FiscalDataUnavailable
    redirect_to new_cart_checkout_path(@cart), alert: t("checkout.fiscal_data_unavailable")
  rescue OrderSubmission::Unavailable
    redirect_to new_cart_checkout_path(@cart), alert: t("checkout.unavailable")
  rescue OrderSubmission::Changed
    redirect_to new_cart_checkout_path(@cart), alert: t("checkout.changed")
  rescue OrderSubmission::InvalidConfirmation
    redirect_to new_cart_checkout_path(@cart), alert: t("checkout.invalid_confirmation")
  end

  private
    def require_checkout_enabled
      head :not_found unless Rails.configuration.x.order_checkout_enabled
    end

    def load_cart
      @cart = policy_scope(Cart).includes(:shop).find(params[:cart_id])
      authorize @cart, :show?
    end

    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end
end
