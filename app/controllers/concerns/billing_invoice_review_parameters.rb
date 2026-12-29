module BillingInvoiceReviewParameters
  private
    def review_details!(input, preparation:)
      required = %w[customer deliveries discount late_penalty operation_confirmed customer_vat_number gaec]
      review_keys!(input, required:, optional: %w[continuation issuer exemptions fee_qualifications late_approval])
      %w[issuer exemptions fee_qualifications].each do |field|
        raise ActionController::BadRequest if input.key?(field) && input[field].nil?
      end
      context = preparation.context
      review_context!(context.is_a?(Hash) && preparation.fresh_produce.is_a?(Hash))

      issuer = review_issuer!(input[:issuer], context[:issuer_identity])
      customer = review_customer!(input[:customer], context)
      payment = context[:payment]
      review_context!(payment.is_a?(BillingB2bFreshProducePayment::Result) &&
        payment.due_on.instance_of?(Date) && [ true, false ].include?(payment.payable_on_receipt))
      deliveries, deadlines = review_deliveries!(input[:deliveries], context[:deliveries], payment.deadlines)
      discount = review_discount!(input[:discount], payment.due_on)
      penalty = review_penalty!(input[:late_penalty])
      raise ActionController::BadRequest unless boolean_parameter!(input[:operation_confirmed]) == true

      vat = input[:customer_vat_number]
      review_text!(vat, allow_blank: true)
      gaec = review_gaec!(input[:gaec], issuer)
      exemptions = review_exemptions!(input[:exemptions], context[:exemptions])
      fees = review_fees!(input[:fee_qualifications], context[:fee_requirements], context[:deliveries])
      fresh = preparation.fresh_produce.deep_dup
      review_context!(fresh.key?(:late_approval) && fresh[:late_approval].nil?)
      fresh[:late_approval] = review_late_approval!(input, payment.payable_on_receipt)

      details = {
        issuer:, customer:,
        payment: { due_on: payment.due_on.iso8601, deadlines:, discount:, late_penalty: penalty,
          recovery_indemnity_cents: 4000 },
        operation: { category: "goods", domestic: true, vat_on_debits: false, deliveries: },
        exemption_confirmations: exemptions,
        declarations: { transaction: "french_domestic_non_reverse_charge", customer_vat_number: vat, gaec: },
        fresh_produce: fresh
      }
      [ legal_details_parameter!(ActionController::Parameters.new(details)), fees ]
    end

    def review_issuer!(input, identity)
      fields = BillingLegalSnapshot::ISSUER_FIELDS.map(&:to_s)
      review_context!(identity.is_a?(Hash) && (identity.keys - fields).empty? &&
        identity.values.all? { |value| value.nil? || value.is_a?(String) && value.valid_encoding? })
      review_context!(identity["name"].present?)
      review_context!(fields.none? { |field| identity.key?(field) && identity[field].blank? })
      form = identity["legal_form"]
      if form.blank? || form.match?(/GAEC|groupement agricole d['’]exploitation en commun/i)
        review_context!(%w[vat_number registration capital].all? { |field| identity[field].present? })
      end
      missing = fields.select { |field| identity[field].blank? }
      input = ActionController::Parameters.new if input.nil? && missing.empty?
      review_keys!(input, required: missing)
      fields.to_h do |field|
        value = missing.include?(field) ? input[field] : identity[field]
        review_text!(value)
        [ field, value ]
      end
    end

    def review_customer!(input, context)
      review_keys!(input, required: %w[address siren billing_address_id])
      name = context[:customer_name]
      addresses = context[:billing_addresses]
      review_context!(name.is_a?(String) && name.valid_encoding? && name.present? &&
        addresses.is_a?(Array) && addresses.any? && addresses.all? do |entry|
          entry.is_a?(Array) && entry.size == 2 && entry[0].is_a?(Integer) && entry[0].positive? &&
            entry[1].is_a?(String) && entry[1].valid_encoding? && entry[1].present?
        end)
      ids = addresses.map(&:first)
      review_context!(ids.uniq.size == ids.size)
      id = integer_parameter!(input[:billing_address_id])
      raise ActionController::BadRequest unless ids.include?(id)

      { name:, address: review_text!(input[:address]), siren: review_text!(input[:siren]), billing_address_id: id }
    end

    def review_deliveries!(input, sources, calculated)
      review_context!(sources.is_a?(Array) && sources.any? && calculated.is_a?(Array) &&
        sources.size == calculated.size)
      source_by_id = {}
      sources.each do |source|
        review_context!(source.is_a?(Hash) && source.keys.sort == %i[fee_cents note_id payment_terms] &&
          source[:note_id].is_a?(Integer) && source[:note_id].positive? &&
          source[:fee_cents].is_a?(Integer) && source[:fee_cents] >= 0 &&
          (source[:payment_terms].nil? || source[:payment_terms].is_a?(String) && source[:payment_terms].valid_encoding?) &&
          !source_by_id.key?(source[:note_id]))
        source_by_id[source[:note_id]] = source
      end
      dates = {}
      calculated.each do |deadline|
        review_context!(deadline.is_a?(Hash) && deadline["note_id"].is_a?(Integer) &&
          source_by_id.key?(deadline["note_id"]) && !dates.key?(deadline["note_id"]) &&
          deadline["initial_due_on"].is_a?(String) &&
          deadline["initial_due_on"].match?(/\A\d{4}-\d{2}-\d{2}\z/))
        review_iso_date!(deadline["initial_due_on"])
        dates[deadline["note_id"]] = deadline["initial_due_on"]
      end
      raise ActionController::BadRequest unless input.is_a?(Array) && input.size == sources.size

      seen = []
      rows = input.map do |entry|
        review_keys!(entry, required: %w[note_id address validation_reference purchase_order_status purchase_order_references],
          optional: %w[fee_kind fee_description source_terms_confirmed])
        id = integer_parameter!(entry[:note_id])
        raise ActionController::BadRequest unless source_by_id.key?(id) && !seen.include?(id)
        seen << id
        source = source_by_id.fetch(id)
        references = review_references!(entry[:purchase_order_status], entry[:purchase_order_references])
        fee = if source[:fee_cents].positive?
          raise ActionController::BadRequest unless entry.key?(:fee_kind) && entry.key?(:fee_description) &&
            entry[:fee_kind] == "accessory"
          { kind: entry[:fee_kind], description: review_text!(entry[:fee_description]) }
        else
          raise ActionController::BadRequest if entry.key?(:fee_kind) || entry.key?(:fee_description)
          nil
        end
        terms = if source[:payment_terms].present?
          raise ActionController::BadRequest unless entry.key?(:source_terms_confirmed) &&
            boolean_parameter!(entry[:source_terms_confirmed]) == true
          true
        else
          raise ActionController::BadRequest if entry.key?(:source_terms_confirmed)
          nil
        end
        delivery = { note_id: id, address: review_text!(entry[:address]),
          purchase_order_status: entry[:purchase_order_status], purchase_order_references: references, fee: }
        deadline = { note_id: id, latest_due_on: dates.fetch(id),
          validation_reference: review_text!(entry[:validation_reference]), source_terms_confirmed: terms }
        [ delivery, deadline ]
      end
      [ rows.map(&:first), rows.map(&:last) ]
    end

    def review_references!(status, value)
      review_text!(value, allow_blank: true)
      references = value.lines.map(&:strip).reject(&:empty?)
      raise ActionController::BadRequest unless references.uniq.size == references.size &&
        (status == "none" && references.empty? || status == "present" && references.any?)
      references.each { |reference| review_text!(reference) }
      references
    end

    def review_discount!(input, due_on)
      review_keys!(input, required: %w[kind], optional: %w[rate_percent base until_on])
      case input[:kind]
      when "none"
        %w[rate_percent base until_on].each { |field| review_empty_field!(input, field) }
        { kind: "none" }
      when "percentage"
        review_keys!(input, required: %w[kind rate_percent base until_on])
        rate = review_percent!(input[:rate_percent], maximum: 100)
        base = input[:base]
        date = review_text!(input[:until_on])
        raise ActionController::BadRequest unless %w[invoice_ht invoice_ttc].include?(base) &&
          review_iso_date!(date) < due_on
        { kind: "percentage", rate_percent: rate, base:, until_on: date }
      else
        raise ActionController::BadRequest
      end
    end

    def review_penalty!(input)
      review_keys!(input, required: %w[kind validation_reference], optional: %w[rate_percent])
      reference = review_text!(input[:validation_reference])
      case input[:kind]
      when "ecb_plus_10_points"
        review_empty_field!(input, "rate_percent")
        { kind: "ecb_plus_10_points", validation_reference: reference }
      when "fixed_annual_rate"
        { kind: "fixed_annual_rate", rate_percent: review_percent!(input[:rate_percent]), validation_reference: reference }
      else
        raise ActionController::BadRequest
      end
    end

    def review_gaec!(input, issuer)
      review_keys!(input, required: %w[status], optional: %w[confirmed capital_nature])
      pattern = /\bGAEC\b|groupement agricole d['’]exploitation en commun/i
      is_gaec = issuer.fetch("legal_form").match?(pattern)
      raise ActionController::BadRequest if issuer.fetch("name").match?(pattern) && !is_gaec
      case input[:status]
      when "not_gaec"
        raise ActionController::BadRequest if is_gaec
        %w[confirmed capital_nature].each { |field| review_empty_field!(input, field) }
        { status: "not_gaec" }
      when "approved"
        review_keys!(input, required: %w[status confirmed capital_nature])
        raise ActionController::BadRequest unless is_gaec && boolean_parameter!(input[:confirmed]) == true &&
          %w[fixed variable].include?(input[:capital_nature])
        capital = issuer.fetch("capital")
        raise ActionController::BadRequest unless capital.match?(BillingLegalSnapshot::GAEC_CAPITAL) &&
          !(capital.match?(/\b(?:capital\s+)?variable\b/i) && input[:capital_nature] != "variable") &&
          !(capital.match?(/\b(?:capital\s+)?fixe\b/i) && input[:capital_nature] != "fixed")
        { status: "approved", confirmed: true, capital_nature: input[:capital_nature] }
      else
        raise ActionController::BadRequest
      end
    end

    def review_exemptions!(input, expected)
      review_context!(expected.is_a?(Array) && expected.all? { |ref| ref.is_a?(String) && ref.valid_encoding? && ref.present? } &&
        expected.uniq.size == expected.size)
      input = [] if input.nil? && expected.empty?
      raise ActionController::BadRequest unless input.is_a?(Array) && input.size == expected.size
      seen = []
      input.map do |entry|
        review_keys!(entry, required: %w[tax_legal_reference legal_mention confirmed])
        reference = review_text!(entry[:tax_legal_reference])
        raise ActionController::BadRequest unless expected.include?(reference) && !seen.include?(reference) &&
          boolean_parameter!(entry[:confirmed]) == true
        seen << reference
        { tax_legal_reference: reference, legal_mention: review_text!(entry[:legal_mention]), confirmed: true }
      end
    end

    def review_fees!(input, requirements, sources)
      review_context!(requirements.is_a?(Array))
      expected = {}
      normalized = []
      requirements.each do |requirement|
        review_context!(requirement.is_a?(Hash) && requirement.keys.sort == %i[note_id qualifications rate] &&
          requirement[:note_id].is_a?(Integer) && requirement[:note_id].positive? &&
          requirement[:rate].is_a?(String) && requirement[:rate].match?(/\A(?:0|[1-9]\d{0,2})(?:\.\d{1,4})?\z/) &&
          requirement[:qualifications].is_a?(Array) && requirement[:qualifications].any? &&
          requirement[:qualifications].uniq.size == requirement[:qualifications].size)
        key = [ requirement[:note_id], requirement[:rate] ]
        normalized_key = [ requirement[:note_id], BigDecimal(requirement[:rate]) ]
        review_context!(!expected.key?(key) && !normalized.include?(normalized_key) &&
          sources.any? { |source| source[:note_id] == requirement[:note_id] && source[:fee_cents].positive? })
        normalized << normalized_key
        requirement[:qualifications].each do |option|
          review_context!(option.is_a?(Hash) && option.keys.sort == %i[tax_legal_reference tax_treatment] &&
            option[:tax_treatment].is_a?(String) && option[:tax_treatment].valid_encoding? &&
            (option[:tax_legal_reference].nil? ||
              option[:tax_legal_reference].is_a?(String) && option[:tax_legal_reference].valid_encoding?))
        end
        expected[key] = requirement
      end
      input = [] if input.nil? && expected.empty?
      raise ActionController::BadRequest unless input.is_a?(Array) && input.size == expected.size
      seen = []
      input.map do |entry|
        review_keys!(entry, required: %w[delivery_note_id tax_rate_percent qualification evidence_reference])
        id = integer_parameter!(entry[:delivery_note_id])
        rate = review_text!(entry[:tax_rate_percent])
        key = [ id, rate ]
        raise ActionController::BadRequest unless expected.key?(key) && !seen.include?(key)
        seen << key
        index = integer_parameter!(entry[:qualification], allow_zero: true)
        options = expected.fetch(key).fetch(:qualifications)
        raise ActionController::BadRequest unless index < options.size
        option = options[index]
        { delivery_note_id: id, tax_rate_percent: rate, tax_treatment: option[:tax_treatment],
          tax_legal_reference: option[:tax_legal_reference], evidence_reference: review_text!(entry[:evidence_reference], max: 500) }
      end
    end

    def review_late_approval!(input, payable_on_receipt)
      unless payable_on_receipt
        raise ActionController::BadRequest if input.key?(:late_approval)
        return nil
      end
      approval = input[:late_approval]
      review_keys!(approval, required: %w[confirmed reason])
      raise ActionController::BadRequest unless boolean_parameter!(approval[:confirmed]) == true
      { confirmed: true, reason: review_text!(approval[:reason], max: 200) }
    end

    def review_keys!(input, required:, optional: [])
      raise ActionController::BadRequest unless input.is_a?(ActionController::Parameters) &&
        (required - input.keys).empty? && (input.keys - required - optional).empty?
    end

    def review_text!(value, allow_blank: false, max: 2000)
      raise ActionController::BadRequest unless value.is_a?(String) && value.valid_encoding? &&
        value.length <= max && (allow_blank || value.strip.present?)
      value
    end

    def review_empty_field!(input, field)
      return unless input.key?(field)
      value = input[field]
      raise ActionController::BadRequest unless value.is_a?(String) && value.valid_encoding? && value.strip.empty?
    end

    def review_percent!(value, maximum: nil)
      review_text!(value)
      raise ActionController::BadRequest unless value.match?(/\A(?:0|[1-9]\d{0,6})(?:\.\d{1,4})?\z/)
      number = BigDecimal(value)
      raise ActionController::BadRequest unless number.positive? && (maximum.nil? || number <= maximum)
      value
    end

    def review_iso_date!(value)
      raise ActionController::BadRequest unless value.is_a?(String) && value.match?(/\A\d{4}-\d{2}-\d{2}\z/)
      Date.iso8601(value)
    rescue Date::Error
      raise ActionController::BadRequest
    end

    def review_context!(condition)
      raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless condition
    end
end
