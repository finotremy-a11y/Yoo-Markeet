module Seller
  class BillingB2cHandoversController < BaseController
    before_action :require_test_handover
    around_action :with_shop
    rate_limit to: 30, within: 3.minutes, only: %i[create update destroy],
      with: -> { redirect_to seller_orders_path, alert: t("flash.rate_limited") }

    def create
      order = authorized_order
      input = params.require(:billing_b2c_handover)
      raise ActionController::BadRequest unless input.is_a?(ActionController::Parameters) &&
        input.keys.sort == %w[attested items request_key] && input[:attested] == "1" &&
        input[:items].is_a?(Array) && input[:items].all? { |item|
          item.is_a?(ActionController::Parameters) && item.keys.sort == %w[order_item_id quantity]
        }

      values = input.permit(:request_key, items: %i[order_item_id quantity])
      items = values[:items]
      raise ActionController::BadRequest unless items.is_a?(Array)

      snapshot = items.reject { |item| item[:quantity].blank? }.map do |item|
        { order_item_id: Integer(item[:order_item_id], exception: false), quantity: item[:quantity] }
      end
      event = BillingB2cHandover.record!(actor: Current.user, order_id: order.id, request_key: values[:request_key], items: snapshot)
      case issue_home_invoice(order:, event:, request_key: values[:request_key])
      when :pending
        return redirect_to seller_order_path(order), alert: t("invoicing.b2c_handover.invoice_pending")
      when :created
        return redirect_to seller_order_path(order), notice: t("invoicing.b2c_handover.created_with_invoice")
      end
      redirect_to seller_order_path(order), notice: t("invoicing.b2c_handover.created")
    rescue BillingB2cHandover::Invalid, BillingB2cFollowupGuard::Unavailable
      redirect_to seller_order_path(order), alert: t("invoicing.b2c_handover.invalid")
    end

    def destroy
      order = authorized_order
      input = params.require(:billing_b2c_handover)
      raise ActionController::BadRequest unless input.is_a?(ActionController::Parameters) &&
        input.keys.sort == %w[attested event_id request_key] && input[:attested] == "1"

      BillingB2cHandover.invalidate!(actor: Current.user, order_id: order.id, request_key: input[:request_key],
        original_event_id: Integer(input[:event_id], exception: false))
      redirect_to seller_order_path(order), notice: t("invoicing.b2c_handover.withdrawn")
    rescue BillingB2cHandover::Invalid
      redirect_to seller_order_path(order), alert: t("invoicing.b2c_handover.invalid")
    end

    def update
      order = authorized_order
      input = params.require(:billing_b2c_handover)
      raise ActionController::BadRequest unless input.is_a?(ActionController::Parameters) &&
        input.keys.sort == %w[attested event_id items reason request_key] && input[:attested] == "1" &&
        input[:items].is_a?(Array) && input[:items].all? { |item|
          item.is_a?(ActionController::Parameters) && item.keys.sort == %w[order_item_id quantity]
        }

      values = input.permit(:request_key, :event_id, :reason, items: %i[order_item_id quantity])
      items = values[:items].reject { |item| item[:quantity].blank? }.map do |item|
        { order_item_id: Integer(item[:order_item_id], exception: false), quantity: item[:quantity] }
      end
      event = BillingB2cHandover.amend!(actor: Current.user, order_id: order.id, request_key: values[:request_key],
        original_event_id: Integer(values[:event_id], exception: false), reason: values[:reason], items:)
      if values[:reason] == "attestation_error"
        case issue_home_invoice(order:, event:, request_key: values[:request_key])
        when :pending
          return redirect_to seller_order_path(order), alert: t("invoicing.b2c_handover.invoice_pending")
        when :created
          return redirect_to seller_order_path(order), notice: t("invoicing.b2c_handover.corrected_with_invoice")
        end
      end
      notice = values[:reason] == "attestation_error" ? "corrected" : "credit_required"
      redirect_to seller_order_path(order), notice: t("invoicing.b2c_handover.#{notice}")
    rescue BillingB2cHandover::Invalid, BillingB2cFollowupGuard::Unavailable
      redirect_to seller_order_path(order), alert: t("invoicing.b2c_handover.invalid")
    end

    private
      def issue_home_invoice(order:, event:, request_key:)
        mode = Order.where(id: order.id).pick(:confirmed_fulfillment)&.dig("point", "mode")
        return :not_applicable unless mode == "delivery" && ENV[BillingB2cInvoiceWorkflow::FLAG] == "1"
        return :pending unless BillingB2cInvoiceWorkflow.available? && Current.shop_access.owner?

        if ENV[BillingB2cFollowupGuard::FLAG] == "1"
          return :pending unless BillingB2cFollowup.exists?(shop_id: order.shop_id, order_id: order.id)

          evaluation = BillingB2cFollowupWorkflow.evaluate!(actor: Current.user, order_id: order.id,
            handover_event_id: event.id, request_key:, pickup_invoice_requested: false)
          return :pending unless evaluation.result == "eligible"
        end
        BillingB2cInvoiceWorkflow.issue!(actor: Current.user, order_id: order.id, request_key:,
          pickup_invoice_requested: false)
        :created
      rescue BillingB2cInvoiceWorkflow::Invalid, BillingB2cInvoiceWorkflow::Unavailable,
          BillingDocumentFileArchive::InvalidFile, BillingDocumentFileArchive::IntegrityError,
          BillingDocumentFileArchive::MissingFile, BillingDocumentFileArchive::FileTooLarge,
          BillingWorkflow::Invalid, BillingWorkflow::SchemaUnavailable,
          BillingB2cFollowupGuard::Unavailable, BillingB2cFollowupWorkflow::Invalid,
          ActiveRecord::RecordNotFound, ActiveRecord::RecordInvalid, Pundit::NotAuthorizedError => error
        Rails.logger.warn("B2C test invoice after handover unavailable: #{error.class}")
        :pending
      end

      def require_test_handover
        head :not_found unless BillingB2cHandoverAccess.available?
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
