module Seller
  class BillingB2cFollowupsController < BaseController
    before_action :require_test_followup
    around_action :with_shop
    rate_limit to: 30, within: 3.minutes, only: :create,
      with: -> { redirect_to seller_b2c_followups_path, alert: t("flash.rate_limited") }

    def index
      authorize @shop, :show?
      BillingB2cInvoiceWorkflow.send(:with_selected_owner!, actor: Current.user) do |_user, shop|
        orders = policy_scope(Order, policy_scope_class: SellerOrderPolicy::Scope).select(:id)
        @pagy, @followups = pagy(:offset,
          BillingB2cFollowup.where(shop_id: shop.id, order_id: orders).order(created_at: :desc, id: :desc))
        ids = @followups.map(&:id)
        @evaluations = BillingB2cFollowupEvaluation.where(shop_id: shop.id, followup_id: ids)
          .select("DISTINCT ON (followup_id) billing_b2c_followup_evaluations.*")
          .order(:followup_id, created_at: :desc, id: :desc).index_by(&:followup_id)
        @document_order_ids = BillingDocument.where(shop_id: shop.id, kind: "invoice",
          b2c_order_id: @followups.map(&:order_id)).pluck(:b2c_order_id)
      end
    end

    def create
      order = policy_scope(Order, policy_scope_class: SellerOrderPolicy::Scope)
        .select(:id, :shop_id).find(params[:order_id])
      authorize order, :show?, policy_class: SellerOrderPolicy
      input = params.require(:billing_b2c_followup)
      raise ActionController::BadRequest unless input.is_a?(ActionController::Parameters) &&
        input.keys.sort == %w[handover_event_id pickup_invoice_requested request_key] &&
        %w[0 1].include?(input[:pickup_invoice_requested])

      BillingB2cFollowupWorkflow.evaluate!(actor: Current.user, order_id: order.id,
        handover_event_id: Integer(input[:handover_event_id], exception: false), request_key: input[:request_key],
        pickup_invoice_requested: input[:pickup_invoice_requested] == "1")
      redirect_to seller_b2c_followups_path, notice: t("invoicing.b2c_followup.evaluated")
    rescue BillingB2cFollowupWorkflow::Invalid
      redirect_to seller_b2c_followups_path, alert: t("invoicing.b2c_followup.invalid")
    rescue BillingB2cFollowupGuard::Unavailable => error
      Rails.logger.warn("B2C follow-up evaluation unavailable: #{error.class}")
      redirect_to seller_orders_path, alert: t("invoicing.b2c_followup.unavailable")
    end

    private
      def require_test_followup
        unless Rails.env.test? && ENV[BillingB2cFollowupGuard::FLAG] == "1"
          head :not_found
          return
        end
        BillingB2cFollowupGuard.verify!
      rescue BillingB2cFollowupGuard::Unavailable => error
        Rails.logger.warn("B2C follow-up unavailable: #{error.class}")
        render plain: t("invoicing.b2c_followup.unavailable"), status: :service_unavailable
      end

      def with_shop(&block)
        @shop = Current.shop_access&.shop || raise(ActiveRecord::RecordNotFound)
        ActsAsTenant.with_tenant(@shop, &block)
      end
  end
end
