class ProfessionalCartContextsController < ApplicationController
  around_action :without_tenant
  before_action :require_checkout_enabled, :require_verified_email, :load_cart
  rate_limit to: 20, within: 3.minutes, only: :update, with: -> { redirect_to carts_path, alert: t("flash.rate_limited") }

  def edit
    response.headers["Cache-Control"] = "no-store"
    ActsAsTenant.with_tenant(@cart.shop) do
      customer_ids = ProfessionalCustomerAccess.active.where(user_id: Current.user.id, can_order: true).select(:professional_customer_id)
      @pagy, @customers = pagy(:offset, ProfessionalCustomer.available.where(id: customer_ids).order(:name, :id))
      @customer = ProfessionalCustomer.available.where(id: customer_ids).find_by(id: @cart.professional_customer_id)
      if @customer
        @contacts_pagy, @contacts = pagy(:offset, @customer.professional_contacts.available.order(:name, :id), page_key: "contacts_page")
      end
    end
  end

  def update
    values = params.require(:professional_context).permit(:professional_customer_id, :ordering_contact_id, :delivery_contact_id, :billing_contact_id)
    parsed = values.to_h.transform_values do |value|
      raise OrderSubmission::InvalidConfirmation unless value.is_a?(String) && (value.empty? || value.match?(/\A[1-9]\d*\z/))

      value.empty? ? nil : Integer(value, exception: false)
    end.symbolize_keys
    ActsAsTenant.with_tenant(@cart.shop) do
      ProfessionalCartContext.update!(cart: @cart, actor: Current.user,
        customer_id: parsed.delete(:professional_customer_id), contacts: parsed)
    end
    redirect_to edit_cart_professional_context_path(@cart), notice: t("professionals.saved")
  rescue OrderSubmission::Unavailable, OrderSubmission::InvalidConfirmation, ActiveRecord::RecordInvalid
    redirect_to edit_cart_professional_context_path(@cart), alert: t("professionals.invalid_context")
  end

  private
    def load_cart
      @cart = policy_scope(Cart).includes(:shop).find(params[:cart_id])
      authorize @cart, :show?
    end

    def require_checkout_enabled
      head :not_found unless Rails.configuration.x.order_checkout_enabled
    end

    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end
end
