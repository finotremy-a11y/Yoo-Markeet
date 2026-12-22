module Seller
  class BillingB2cCreditsController < BaseController
    before_action :require_test_credit
    around_action :with_shop
    rate_limit to: 30, within: 3.minutes, only: :create,
      with: -> { redirect_to seller_orders_path, alert: t("flash.rate_limited") }

    def create
      order = authorized_order
      input = params.require(:billing_b2c_credit)
      raise ActionController::BadRequest unless input.is_a?(ActionController::Parameters)
      invoice_id = invoice_id_for!(order)
      if input.keys.sort == %w[all_fees reason request_key total_goods] &&
          input[:all_fees] == "1" && input[:total_goods] == "1"
        BillingB2cCreditWorkflow.issue!(actor: Current.user, order_id: order.id, invoice_id:,
          request_key: input[:request_key], reason: input[:reason], total_goods: true, all_fees: true)
        notice = "created"
      else
        issue_partial!(order:, invoice_id:, input:)
        notice = "partial_created"
      end
      redirect_to seller_order_path(order), notice: t("invoicing.b2c_credit.#{notice}")
    rescue BillingB2cCreditWorkflow::Invalid => error
      message = error.code == :partial_credit_disabled ? "partial_disabled" : "invalid"
      redirect_to seller_order_path(order), alert: t("invoicing.b2c_credit.#{message}")
    end

    def show
      order = authorized_order
      credit_id = params[:id] && Integer(params[:id], exception: false)
      raise ActiveRecord::RecordNotFound if params[:id] && (!credit_id || credit_id <= 0)
      bytes = BillingB2cCreditWorkflow.read!(actor: Current.user, order_id: order.id,
        invoice_id: invoice_id_for!(order), credit_id:)
      response.headers["Cache-Control"] = "private, no-store"
      send_data bytes, type: "application/pdf", disposition: "attachment", filename: "avoir-TEST.pdf"
    rescue BillingDocumentFileArchive::MissingFile, BillingDocumentFileArchive::InvalidFile,
        BillingDocumentFileArchive::IntegrityError
      render plain: t("invoicing.billing_storage_unavailable"), status: :service_unavailable
    rescue BillingB2cCreditWorkflow::Invalid => error
      raise unless error.code == :credit_unavailable

      head :not_found
    end

    private
      def require_test_credit
        head :not_found unless BillingB2cCreditWorkflow.available?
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

      def invoice_id_for!(order)
        BillingDocument.where(shop_id: order.shop_id, b2c_order_id: order.id, kind: "invoice").pick(:id) ||
          raise(ActiveRecord::RecordNotFound)
      end

      def issue_partial!(order:, invoice_id:, input:)
        unless [ %w[attested event_id fees lines request_key], %w[attested event_id lines request_key] ].include?(input.keys.sort) &&
            input[:attested] == "1" && input[:lines].is_a?(Array) &&
            (input[:fees].nil? || input[:fees].is_a?(Array)) &&
            input[:lines].all? { |line| line.is_a?(ActionController::Parameters) && line.keys.sort == %w[order_item_id quantity] } &&
            (input[:fees] || []).all? { |fee| fee.is_a?(ActionController::Parameters) && fee.keys.sort == %w[allocation_key commercial_cents] }
          raise ActionController::BadRequest
        end
        values = input.permit(:request_key, :event_id, lines: %i[order_item_id quantity],
          fees: %i[allocation_key commercial_cents])
        lines = values[:lines].reject { |line| line[:quantity].blank? }.map do |line|
          { order_item_id: Integer(line[:order_item_id], exception: false), quantity: line[:quantity] }
        end
        fees = (values[:fees] || []).reject { |fee| fee[:commercial_cents].blank? }.map do |fee|
          { allocation_key: fee[:allocation_key], commercial_cents: Integer(fee[:commercial_cents], exception: false) }
        end
        BillingB2cPartialCreditWorkflow.issue!(actor: Current.user, order_id: order.id, invoice_id:,
          request_key: values[:request_key], handover_event_id: Integer(values[:event_id], exception: false), lines:, fees:)
      end
  end
end
