module Seller
  class ProfessionalCustomersController < ApplicationController
    around_action :with_shop
    rate_limit to: 30, within: 3.minutes, only: %i[create update], with: -> { redirect_to seller_professional_customers_path, alert: t("flash.rate_limited") }

    def index
      @pagy, @customers = pagy(:offset, policy_scope(ProfessionalCustomer).order(:name, :id))
    end

    def new
      @customer = ProfessionalCustomer.new(shop: @shop)
      authorize @customer
    end

    def create
      @customer = ProfessionalCustomer.new(customer_params.merge(shop: @shop))
      authorize @customer
      if @customer.save
        redirect_to seller_professional_customer_path(@customer), notice: t("professionals.saved")
      else
        render :new, status: :unprocessable_entity
      end
    end

    def edit
      load_customer
    end

    def update
      load_customer
      if @customer.update(customer_params)
        redirect_to seller_professional_customer_path(@customer), notice: t("professionals.saved")
      else
        render :edit, status: :unprocessable_entity
      end
    end

    def show
      load_customer
      @contacts_pagy, @contacts = pagy(:offset,
        policy_scope(ProfessionalContact).where(professional_customer: @customer).order(:name, :id), page_key: "contacts_page")
      @addresses_pagy, @addresses = pagy(:offset,
        policy_scope(ProfessionalAddress).where(professional_customer: @customer).order(:id), page_key: "addresses_page")
      @accesses_pagy, @accesses = pagy(:offset,
        policy_scope(ProfessionalCustomerAccess).where(professional_customer: @customer).includes(:user, :professional_customer).order(:id), page_key: "accesses_page")
      @events_pagy, @events = pagy(:offset, @customer.professional_customer_events.order(id: :desc), page_key: "events_page")
      @orders_pagy, @orders = pagy(:offset, policy_scope(Order, policy_scope_class: SellerOrderPolicy::Scope)
        .where(professional_customer: @customer).order(id: :desc), page_key: "orders_page")
      @drafts_pagy, @drafts = pagy(:offset, policy_scope(InvoiceDraft)
        .where(professional_customer: @customer).order(id: :desc), page_key: "drafts_page")
    end

    private
      def load_customer
        @customer = policy_scope(ProfessionalCustomer).find(params[:id])
        authorize @customer
      end

      def with_shop(&block)
        @shop = Current.user.shop || raise(ActiveRecord::RecordNotFound)
        @shop.with_lock do
          authorize @shop, :update?
          ActsAsTenant.with_tenant(@shop, &block)
        end
      end

      def customer_params
        values = params.require(:professional_customer).permit(:name, :reference, :commercial_terms, :payment_terms, :instructions)
        if params[:professional_customer].key?(:archived)
          values[:archived_at] = ActiveModel::Type::Boolean.new.cast(params[:professional_customer][:archived]) ? Time.current : nil
        end
        values
      end
  end
end
