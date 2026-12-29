module Seller
  class BillingRequestsController < BaseController
    before_action :require_billing
    around_action :with_shop
    rate_limit to: 15, within: 3.minutes, if: -> { action_name == "create" },
      with: -> { render plain: t("flash.rate_limited"), status: :too_many_requests }

    rescue_from "BillingWorkflow::Invalid", with: :render_invalid_billing_request
    rescue_from "BillingWorkflow::FeatureDisabled", with: :render_billing_disabled
    rescue_from "BillingWorkflow::SchemaUnavailable", with: :render_billing_schema_unavailable
    rescue_from "BillingOriginalIssuanceWorkflow::Unavailable", with: :render_billing_disabled
    rescue_from "BillingOriginalIssuanceWorkflow::AmbientTransaction",
      "BillingDocumentFileArchive::InvalidFile", "BillingDocumentFileArchive::FileTooLarge",
      "BillingDocumentFileArchive::MissingFile", "BillingDocumentFileArchive::IntegrityError",
      with: :render_billing_storage_unavailable
    rescue_from "BillingPgFileLab::Unavailable", "BillingPgFileLab::InvalidFile", "BillingPgFileLab::FileTooLarge",
      "BillingPgFileLab::MissingFile", "BillingPgFileLab::IntegrityError", "BillingPgFileLab::AmbientTransaction",
      "BillingDocumentPdf::FeatureDisabled", "BillingDocumentPdf::MissingData", "BillingDocumentPdf::UnsupportedCharacter",
      "BillingDocumentPdf::RowTooLarge", "ActiveRecord::StatementInvalid", "ActiveRecord::ConnectionNotEstablished",
      with: :render_billing_storage_unavailable

    private
      def require_billing
        raise ActiveRecord::RecordNotFound unless BillingFeature.enabled?
      end

      def with_shop
        ActsAsTenant.with_tenant(Current.shop_access.shop) { yield }
      end

      def integer_parameter!(value, allow_zero: false)
        integer = if value.is_a?(Integer)
          value
        elsif value.is_a?(String) && value.length <= 19 && value.match?(/\A(?:0|[1-9]\d*)\z/)
          Integer(value, 10)
        end
        minimum = allow_zero ? 0 : 1
        raise ActionController::BadRequest unless integer&.between?(minimum, 9_223_372_036_854_775_807)

        integer
      end

      def legal_identity_parameter!(input)
        validate_parameter_keys!(input, %w[issuer customer])
        validate_parameter_keys!(input[:issuer], BillingLegalSnapshot::ISSUER_FIELDS.map(&:to_s))
        validate_parameter_keys!(input[:customer], BillingLegalSnapshot::CUSTOMER_FIELDS.map(&:to_s))
        values = input.permit(issuer: BillingLegalSnapshot::ISSUER_FIELDS, customer: BillingLegalSnapshot::CUSTOMER_FIELDS)
          .to_h.deep_symbolize_keys
        values.fetch(:customer)[:billing_address_id] = integer_parameter!(values.fetch(:customer)[:billing_address_id])
        values
      end

      def legal_details_parameter!(input)
        if input.is_a?(ActionController::Parameters) && input.key?(:fresh_produce)
          validate_parameter_keys!(input, %w[issuer customer payment operation exemption_confirmations declarations fresh_produce])
          return legal_details_parameter!(input.except(:fresh_produce))
            .merge(fresh_produce: fresh_produce_parameter!(input[:fresh_produce]))
        end
        if input.is_a?(ActionController::Parameters) && input.key?(:declarations)
          validate_parameter_keys!(input, %w[issuer customer payment operation exemption_confirmations declarations])
          return legal_details_v3_parameter!(input.except(:declarations)).merge(declarations: declarations_parameter!(input[:declarations]))
        end
        if input.is_a?(ActionController::Parameters) && input.key?(:exemption_confirmations)
          return legal_details_v3_parameter!(input)
        end

        validate_parameter_keys!(input, %w[issuer customer payment operation])
        identity = legal_identity_parameter!(input.slice(:issuer, :customer))
        validate_parameter_keys!(input[:payment], BillingLegalSnapshot::PAYMENT_FIELDS.map(&:to_s))
        validate_parameter_keys!(input[:operation], BillingLegalSnapshot::OPERATION_FIELDS.map(&:to_s))
        deliveries = input[:operation][:deliveries]
        raise ActionController::BadRequest unless deliveries.is_a?(Array)

        deliveries.each do |delivery|
          next if delivery.is_a?(ActionController::Parameters) && delivery.keys.sort == %w[address note_id]

          validate_parameter_keys!(delivery, %w[note_id address purchase_order_references])
          raise ActionController::BadRequest unless delivery[:purchase_order_references].is_a?(Array) &&
            delivery[:purchase_order_references].all? { |reference| reference.is_a?(String) }
        end
        values = input.permit(payment: BillingLegalSnapshot::PAYMENT_FIELDS,
          operation: [ :category, :domestic, :vat_on_debits,
            { deliveries: [ :note_id, :address, { purchase_order_references: [] } ] } ]).to_h.deep_symbolize_keys
        values.fetch(:payment)[:recovery_indemnity_cents] =
          integer_parameter!(values.fetch(:payment)[:recovery_indemnity_cents], allow_zero: true)
        %i[domestic vat_on_debits].each do |field|
          values[:operation][field] = case values.fetch(:operation)[field]
          when true, "true" then true
          when false, "false" then false
          else raise ActionController::BadRequest
          end
        end
        values.fetch(:operation).fetch(:deliveries).each { |delivery| delivery[:note_id] = integer_parameter!(delivery[:note_id]) }
        identity.merge(values)
      end

      def fresh_produce_parameter!(input)
        validate_parameter_keys!(input, %w[deliveries fiscal_year late_approval])
        deliveries = input[:deliveries]
        raise ActionController::BadRequest unless deliveries.is_a?(Array)

        deliveries.each do |delivery|
          validate_parameter_keys!(delivery, %w[note_id location eligibility contract])
          validate_v3_scalars!(delivery, %i[note_id])
          validate_parameter_keys!(delivery[:location], %w[zone territory confirmed reference])
          validate_parameter_keys!(delivery[:eligibility], %w[confirmed reference])
          validate_parameter_keys!(delivery[:contract], %w[kind due_on confirmed reference])
          validate_v3_scalars!(delivery[:location], %i[zone territory confirmed reference])
          validate_v3_scalars!(delivery[:eligibility], %i[confirmed reference])
          validate_v3_scalars!(delivery[:contract], %i[kind due_on confirmed reference])
        end
        validate_parameter_keys!(input[:fiscal_year], %w[starts_on confirmed reference])
        validate_v3_scalars!(input[:fiscal_year], %i[starts_on confirmed reference])
        approval = input[:late_approval]
        unless approval.nil?
          validate_parameter_keys!(approval, %w[confirmed reason])
          validate_v3_scalars!(approval, %i[confirmed reason])
        end

        values = input.permit(
          deliveries: [ :note_id, { location: %i[zone territory confirmed reference], eligibility: %i[confirmed reference],
            contract: %i[kind due_on confirmed reference] } ],
          fiscal_year: %i[starts_on confirmed reference], late_approval: %i[confirmed reason]
        ).to_h.deep_symbolize_keys
        values[:late_approval] = nil if approval.nil?
        values.fetch(:deliveries).each do |delivery|
          delivery[:note_id] = integer_parameter!(delivery[:note_id])
          %i[location eligibility contract].each do |field|
            delivery.fetch(field)[:confirmed] = boolean_parameter!(delivery.fetch(field)[:confirmed])
          end
        end
        values.fetch(:fiscal_year)[:confirmed] = boolean_parameter!(values.fetch(:fiscal_year)[:confirmed])
        if values[:late_approval]
          values[:late_approval][:confirmed] = boolean_parameter!(values[:late_approval][:confirmed])
        end
        values
      end

      def declarations_parameter!(input)
        validate_parameter_keys!(input, %w[transaction customer_vat_number gaec])
        validate_v3_scalars!(input, %i[transaction customer_vat_number])
        gaec = input[:gaec]
        fields = case gaec.is_a?(ActionController::Parameters) && gaec[:status]
        when "not_gaec" then %w[status]
        when "approved" then %w[status confirmed capital_nature]
        else raise ActionController::BadRequest
        end
        validate_parameter_keys!(gaec, fields)
        validate_v3_scalars!(gaec, fields)
        gaec_values = { status: gaec[:status] }
        if gaec[:status] == "approved"
          gaec_values[:confirmed] = boolean_parameter!(gaec[:confirmed])
          gaec_values[:capital_nature] = gaec[:capital_nature]
        end
        {
          transaction: input[:transaction],
          customer_vat_number: input[:customer_vat_number] == "" ? nil : input[:customer_vat_number],
          gaec: gaec_values
        }
      end

      def legal_details_v3_parameter!(input)
        validate_parameter_keys!(input, %w[issuer customer payment operation exemption_confirmations])
        identity = legal_identity_parameter!(input.slice(:issuer, :customer))
        [ input[:issuer], input[:customer] ].each do |section|
          section.each_pair do |_key, value|
            raise ActionController::BadRequest if value.is_a?(ActionController::Parameters) ||
              value.is_a?(Hash) || value.is_a?(Array)
          end
        end
        input = input.deep_dup
        payment = input[:payment]
        operation = input[:operation]
        validate_parameter_keys!(payment, %w[due_on deadlines discount late_penalty recovery_indemnity_cents])
        validate_parameter_keys!(operation, %w[category domestic vat_on_debits deliveries])
        validate_v3_scalars!(payment, %i[due_on recovery_indemnity_cents])
        validate_v3_scalars!(operation, %i[category domestic vat_on_debits])

        deadlines = payment[:deadlines]
        raise ActionController::BadRequest unless deadlines.is_a?(Array)
        deadlines.each do |deadline|
          fields = %w[note_id latest_due_on validation_reference source_terms_confirmed]
          validate_parameter_keys!(deadline, fields)
          validate_v3_scalars!(deadline, fields)
        end

        discount = payment[:discount]
        discount_fields = case discount.is_a?(ActionController::Parameters) && discount[:kind]
        when "none" then %w[kind]
        when "percentage" then %w[kind rate_percent base until_on]
        else raise ActionController::BadRequest
        end
        validate_parameter_keys!(discount, discount_fields)
        validate_v3_scalars!(discount, discount_fields)

        late_penalty = payment[:late_penalty]
        penalty_fields = case late_penalty.is_a?(ActionController::Parameters) && late_penalty[:kind]
        when "fixed_annual_rate" then %w[kind rate_percent validation_reference]
        when "ecb_plus_10_points" then %w[kind validation_reference]
        else raise ActionController::BadRequest
        end
        validate_parameter_keys!(late_penalty, penalty_fields)
        validate_v3_scalars!(late_penalty, penalty_fields)

        deliveries = operation[:deliveries]
        raise ActionController::BadRequest unless deliveries.is_a?(Array)
        deliveries.each do |delivery|
          validate_parameter_keys!(delivery, %w[note_id address purchase_order_status purchase_order_references fee])
          validate_v3_scalars!(delivery, %i[note_id address purchase_order_status])
          status = delivery[:purchase_order_status]
          references = delivery[:purchase_order_references]
          raise ActionController::BadRequest unless %w[none present].include?(status) &&
            references.is_a?(Array) && references.all? { |reference| reference.is_a?(String) }
          delivery[:purchase_order_references] = [] if status == "none" && references == [ "" ]
          if status == "present" && (references.empty? || references.any?(&:empty?))
            raise ActionController::BadRequest
          end

          fee = delivery[:fee]
          if fee.nil? || fee == ""
            delivery[:fee] = nil
          else
            validate_parameter_keys!(fee, %w[kind description])
            validate_v3_scalars!(fee, %i[kind description])
          end
        end

        confirmations = input[:exemption_confirmations]
        raise ActionController::BadRequest unless confirmations.is_a?(Array)
        input[:exemption_confirmations] = confirmations = [] if confirmations == [ "" ]
        confirmations.each do |confirmation|
          fields = %w[tax_legal_reference legal_mention confirmed]
          validate_parameter_keys!(confirmation, fields)
          validate_v3_scalars!(confirmation, fields)
        end

        values = input.permit(
          payment: [ :due_on, :recovery_indemnity_cents,
            { deadlines: %i[note_id latest_due_on validation_reference source_terms_confirmed],
              discount: %i[kind rate_percent base until_on],
              late_penalty: %i[kind rate_percent validation_reference] } ],
          operation: [ :category, :domestic, :vat_on_debits,
            { deliveries: [ :note_id, :address, :purchase_order_status,
              { purchase_order_references: [], fee: %i[kind description] } ] } ],
          exemption_confirmations: %i[tax_legal_reference legal_mention confirmed]
        ).to_h.deep_symbolize_keys

        values.fetch(:payment)[:recovery_indemnity_cents] =
          integer_parameter!(values.fetch(:payment)[:recovery_indemnity_cents], allow_zero: true)
        values.fetch(:payment).fetch(:deadlines).each do |deadline|
          deadline[:note_id] = integer_parameter!(deadline[:note_id])
          deadline[:source_terms_confirmed] = boolean_parameter!(deadline[:source_terms_confirmed], allow_nil: true)
        end
        %i[domestic vat_on_debits].each do |field|
          values.fetch(:operation)[field] = boolean_parameter!(values.fetch(:operation)[field])
        end
        values.fetch(:operation).fetch(:deliveries).each_with_index do |delivery, index|
          delivery[:note_id] = integer_parameter!(delivery[:note_id])
          delivery[:fee] = nil if deliveries[index][:fee].nil?
        end
        values.fetch(:exemption_confirmations).each do |confirmation|
          confirmation[:confirmed] = boolean_parameter!(confirmation[:confirmed])
        end
        identity.merge(values)
      end

      def validate_v3_scalars!(input, fields)
        fields.each do |field|
          value = input[field]
          raise ActionController::BadRequest unless value.nil? || value.is_a?(String) ||
            value.is_a?(Numeric) || value == true || value == false || value.is_a?(Date) || value.is_a?(Time)
        end
      end

      def boolean_parameter!(value, allow_nil: false)
        case value
        when true, "true" then true
        when false, "false" then false
        when nil, ""
          raise ActionController::BadRequest unless allow_nil
          nil
        else raise ActionController::BadRequest
        end
      end

      def validate_parameter_keys!(input, keys)
        raise ActionController::BadRequest unless input.is_a?(ActionController::Parameters) && input.keys.sort == keys.sort
      end

      def render_invalid_billing_request(error)
        Rails.logger.info("billing_request_rejected error=#{error.class.name}")
        warning = {
          review_required: "billing_invoice_review.errors.review_required",
          legal_deadline_approval_required: "invoicing.billing_legal_deadline_approval_required",
          contractual_deadline_approval_required: "invoicing.billing_contractual_deadline_approval_required",
          partial_credit_unavailable: "invoicing.billing_partial_credit_unavailable"
        }[error.code]
        return render plain: t(warning), status: :unprocessable_entity if warning

        render plain: t("invoicing.billing_invalid"), status: :unprocessable_entity
      end

      def render_billing_disabled
        head :not_found
      end

      def render_billing_schema_unavailable(error)
        Rails.logger.error("billing_schema_unavailable error=#{error.class.name}")
        render plain: t("invoicing.billing_unavailable"), status: :service_unavailable
      end

      def render_billing_storage_unavailable(error)
        Rails.logger.error("billing_storage_unavailable error=#{error.class.name}")
        render plain: t("invoicing.billing_storage_unavailable"), status: :service_unavailable
      end
  end
end
