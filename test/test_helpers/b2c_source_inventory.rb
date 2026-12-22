# Synthetic test inventory only; this is not an invoice or an e-reporting export.
class B2cSourceInventory
  def self.call(order_id:, actor:)
    BillingB2cTestAccess.with_order!(order_id: order_id, actor: actor, flag: "BILLING_B2C_INVENTORY_TEST") do |order|
      fulfillment = order.confirmed_fulfillment
      mode = fulfillment.dig("point", "mode") if fulfillment.is_a?(Hash) && fulfillment["point"].is_a?(Hash)
      {
        customer_context: order.professional_customer_id ? :professional : :unestablished,
        anonymized: order.anonymized_at.present?,
        status: order.status,
        payment_status: order.payment_status,
        payment_transitions: OrderPaymentRecord.where(shop_id: order.shop_id, order_id: order.id)
          .order(:occurred_at, :id).pluck(:action, :occurred_at),
        confirmed_fulfillment_mode: mode,
        confirmed_fulfillment_at: order.confirmed_fulfillment_at,
        amounts: { subtotal_cents: order.subtotal_cents, fee_cents: order.fee_cents,
                   total_cents: order.total_cents, fee_price_basis: order.fee_price_basis },
        items: order.order_items.map do |item|
          { quantity: item.quantity, unit_code: item.unit_code, unit_price_cents: item.unit_price_cents,
            line_total_cents: item.line_total_cents, price_basis: item.price_basis,
            tax_rate_percent: item.tax_rate_percent, tax_treatment: item.tax_treatment,
            tax_legal_reference_present: item.tax_legal_reference.present? }
        end,
        not_established: %i[consumer_status sale_country invoice_request payment_method
                            durable_contract_confirmation reporting_obligation]
      }
    end
  end
end
