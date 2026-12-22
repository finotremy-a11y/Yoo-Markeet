module Seller
  class BillingCreditsController < BillingRequestsController
    def create
      invoice = policy_scope(BillingDocument).find(params[:billing_invoice_id])
      authorize invoice, :credit?
      input = params.require(:billing_credit)
      unless input.is_a?(ActionController::Parameters) &&
          (input.keys - %w[request_key lines fees expected identity_confirmation credit_intention declarations]).empty?
        raise ActionController::BadRequest
      end
      lines = input[:lines]
      fees = input[:fees] || []
      expected = input[:expected]
      unless lines.is_a?(Array) && lines.all? { |line| line.is_a?(ActionController::Parameters) &&
          line.keys.sort == %w[original_line_id quantity] } &&
          fees.is_a?(Array) && fees.all? { |fee| fee.is_a?(ActionController::Parameters) &&
            fee.keys.sort == %w[commercial_cents original_fee_id] } &&
          expected.is_a?(ActionController::Parameters) &&
          expected.keys.sort == %w[base_cents tax_cents total_cents]
        raise ActionController::BadRequest
      end

      values = input.permit(:request_key, :credit_intention, lines: %i[original_line_id quantity],
        fees: %i[original_fee_id commercial_cents],
        expected: %i[base_cents tax_cents total_cents])
      selected = values.fetch(:lines, []).map do |line|
        { original_line_id: integer_parameter!(line[:original_line_id]), quantity: line[:quantity] }
      end
      selected_fees = values.fetch(:fees, []).map do |fee|
        { original_fee_id: integer_parameter!(fee[:original_fee_id]), commercial_cents: integer_parameter!(fee[:commercial_cents]) }
      end
      totals = values[:expected].to_h.symbolize_keys.transform_values { |value| integer_parameter!(value, allow_zero: true) }
      document = BillingWorkflow.credit!(actor: Current.user, invoice_id: invoice.id,
        lines: selected, fees: selected_fees, expected: totals, request_key: values[:request_key],
        identity_confirmation: legal_identity_parameter!(input[:identity_confirmation]),
        credit_intention: values[:credit_intention],
        declarations: input.key?(:declarations) ? declarations_parameter!(input[:declarations]) : nil)

      status = BillingAccountingPeriodStatus.for_document(document).status
      render json: { id: document.id, number: document.number, accounting_period_status: status }, status: :ok
    end
  end
end
