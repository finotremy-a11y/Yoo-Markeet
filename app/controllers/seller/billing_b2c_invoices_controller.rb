module Seller
  class BillingB2cInvoicesController < BaseController
    before_action :require_test_invoice
    around_action :with_shop
    rate_limit to: 30, within: 3.minutes, only: :create,
      with: -> { redirect_to seller_orders_path, alert: t("flash.rate_limited") }

    def create
      order = authorized_order
      input = params.require(:billing_b2c_invoice)
      raise ActionController::BadRequest unless input.is_a?(ActionController::Parameters) &&
        input.keys.sort == %w[pickup_invoice_requested request_key] &&
        %w[0 1].include?(input[:pickup_invoice_requested])

      BillingB2cInvoiceWorkflow.issue!(actor: Current.user, order_id: order.id, request_key: input[:request_key],
        pickup_invoice_requested: input[:pickup_invoice_requested] == "1")
      redirect_to seller_order_path(order), notice: t("invoicing.b2c_invoice.created")
    rescue BillingB2cInvoiceWorkflow::Invalid, BillingB2cFollowupGuard::Unavailable
      redirect_to seller_order_path(order), alert: t("invoicing.b2c_invoice.invalid")
    end

    def show
      order = authorized_order
      bytes = BillingB2cInvoiceWorkflow.read!(actor: Current.user, order_id: order.id)
      response.headers["Cache-Control"] = "private, no-store"
      send_data bytes, type: "application/pdf", disposition: "attachment", filename: "facture-TEST.pdf"
    rescue BillingDocumentFileArchive::MissingFile, BillingDocumentFileArchive::InvalidFile,
        BillingDocumentFileArchive::IntegrityError
      render plain: t("invoicing.billing_storage_unavailable"), status: :service_unavailable
    rescue BillingB2cInvoiceWorkflow::Invalid => error
      raise unless error.code == :invoice_not_found

      head :not_found
    end

    private
      def require_test_invoice
        head :not_found unless BillingB2cInvoiceWorkflow.available?
      end

      def with_shop(&block)
        shop = Current.shop_access&.shop || raise(ActiveRecord::RecordNotFound)
        ActsAsTenant.with_tenant(shop, &block)
      end

      def authorized_order
        order = policy_scope(Order, policy_scope_class: SellerOrderPolicy::Scope)
          .select(:id, :shop_id).find(params[:order_id])
        authorize order, :show?, policy_class: SellerOrderPolicy
        order
      end
  end
end
