require "bigdecimal"

# Calculates only from the accepted delivery snapshot; it never repairs that snapshot.
class BillingFiscalCalculation
  class Invalid < StandardError
    attr_reader :code

    def initialize(code)
      @code = code
      super(code.to_s)
    end
  end

  def self.invoice!(snapshot, fee_qualifications: [])
    deliveries = snapshot.fetch("deliveries")
    raise Invalid.new(:incomplete_or_invalid_fiscal_source) unless deliveries.is_a?(Array) && deliveries.any?
    choices = fee_choices!(fee_qualifications)
    all_lines = []
    all_fees = []
    source_totals = []
    sources = deliveries.map do |delivery|
      raise Invalid.new(:incomplete_or_invalid_fiscal_source) unless delivery.is_a?(Hash) && delivery["content"].is_a?(Hash)

      content = delivery.fetch("content")
      raise Invalid.new(:incomplete_or_invalid_fiscal_source) unless content["items"].is_a?(Array) && content["items"].any?

      lines = content.fetch("items").map do |item|
        fiscal_line!(item).merge("source_note_id" => delivery.fetch("note_id"), "source_item_id" => item.fetch("id"))
      end
      fee_cents = content.fetch("fee_cents")
      raise Invalid.new(:invalid_fee) unless fee_cents.is_a?(Integer) && fee_cents >= 0
      raise Invalid.new(:commercial_mismatch) unless content.fetch("subtotal_cents") == lines.sum { |line| line.fetch("commercial_cents") } &&
        content.fetch("total_cents") == content.fetch("subtotal_cents") + fee_cents

      all_lines.concat(lines)
      fees = invoice_fees!(lines, fee_cents:, fee_basis: content["fee_price_basis"],
        note_id: delivery.fetch("note_id"), choices:)
      all_fees.concat(fees)
      totals = totals!(lines + fees)
      source_totals << { "source_note_id" => delivery.fetch("note_id"), "totals" => totals }
      compare_accepted!(lines + fees, totals)
      { source_id: delivery.fetch("note_id"), currency: "EUR", entries: entries(lines + fees), totals: ruby_totals(totals) }
    end
    raise Invalid.new(:unused_fee_qualification) if choices.any?
    raise Invalid.new(:commercial_mismatch) unless %w[subtotal_cents fee_cents total_cents].all? do |key|
      snapshot.fetch(key) == deliveries.sum { |delivery| delivery.fetch("content").fetch(key) }
    end
    raise Invalid.new(:mixed_commercial_bases) unless (all_lines + all_fees).map { |line| line.dig("item", "price_basis") }.uniq.one?

    FiscalPreparationReconciliation.call(sources:)
    { "lines" => all_lines, "fees" => all_fees, "sources" => source_totals, "totals" => totals!(all_lines + all_fees) }
  rescue FiscalDocumentTotals::Invalid, FiscalFeeAllocation::Invalid, FiscalPreparationReconciliation::Invalid => error
    raise Invalid.new(error.code), cause: error
  rescue KeyError, ArgumentError => error
    raise Invalid.new(:incomplete_or_invalid_fiscal_source), cause: error
  end

  def self.credit!(originals:, lines:, expected:, original_fees: [], fees: [])
    raise Invalid.new(:invalid_lines) unless lines.is_a?(Array) &&
      lines.all? { |line| line.is_a?(Hash) && line.keys.sort == %i[original_line_id quantity] && line[:original_line_id].is_a?(Integer) } &&
      lines.map { |line| line[:original_line_id] }.uniq.size == lines.size &&
      fees.is_a?(Array) && fees.all? { |fee| fee.is_a?(Hash) && fee.keys.sort == %i[commercial_cents original_fee_id] &&
        fee[:original_fee_id].is_a?(Integer) && fee[:commercial_cents].is_a?(Integer) && fee[:commercial_cents].positive? } &&
      fees.map { |fee| fee[:original_fee_id] }.uniq.size == fees.size && (lines.any? || fees.any?)

    indexed = originals.index_by { |line| line.fetch("original_line_id") }
    calculated = lines.sort_by { |line| line.fetch(:original_line_id) }.map do |line|
      original = indexed[line.fetch(:original_line_id)]
      raise Invalid.new(:original_line_unavailable) unless original

      item = original.fetch("item").deep_dup
      quantity = ExactQuantity.parse(line.fetch(:quantity), fractional: UnitOfMeasure.fractional?(item.fetch("unit_code")))
      raise Invalid.new(:invalid_quantity) unless quantity.positive?

      item["quantity"] = quantity.to_s("F")
      item["line_total_cents"] = ProductPricing.line_total_cents(price_cents: item.fetch("unit_price_cents"), quantity:)
      fiscal_line!(item).merge("original_line_id" => line.fetch(:original_line_id))
    end
    indexed_fees = original_fees.index_by { |fee| fee.fetch("original_fee_id") }
    calculated_fees = fees.sort_by { |fee| fee.fetch(:original_fee_id) }.map do |fee|
      original = indexed_fees[fee.fetch(:original_fee_id)]
      raise Invalid.new(:original_fee_unavailable) unless original

      commercial = fee.fetch(:commercial_cents)
      base = fee_base!(commercial, original.dig("item", "price_basis"), [ BigDecimal(original.fetch("tax_rate_percent")) ])
      original.merge("original_fee_id" => fee.fetch(:original_fee_id), "base_cents" => base, "commercial_cents" => commercial)
    end
    totals = totals!(calculated + calculated_fees)
    compare_accepted!(calculated + calculated_fees, totals)
    fields = %i[base_cents tax_cents total_cents]
    unless expected.is_a?(Hash) && expected.keys.sort == fields.sort && expected.values.all? { |value| value.is_a?(Integer) } &&
        fields.all? { |key| expected.fetch(key) == totals.fetch(key.to_s) }
      raise Invalid.new(:expected_totals_mismatch)
    end
    { "lines" => calculated, "fees" => calculated_fees, "totals" => totals }
  rescue ExactQuantity::Invalid, KeyError, ArgumentError => error
    raise Invalid.new(:invalid_fiscal_line), cause: error
  end

  # Shared arithmetic boundary, independent of delivery-note provenance.
  def self.items!(items:, fee_cents:, fee_basis:)
    raise Invalid.new(:incomplete_or_invalid_fiscal_source) unless items.is_a?(Array) && items.any?
    raise Invalid.new(:invalid_fee) unless fee_cents.is_a?(Integer) && fee_cents >= 0

    lines = items.map { |item| fiscal_line!(item).merge("source_item_id" => item.fetch("id")) }
    fees = allocated_fees!(lines, fee_cents:, fee_basis:, qualifications: {})
    totals = totals!(lines + fees)
    compare_accepted!(lines + fees, totals)
    { "lines" => lines, "fees" => fees, "totals" => totals }
  rescue FiscalFeeAllocation::Invalid => error
    raise Invalid.new(error.code), cause: error
  end

  def self.invoice_fee_requirements!(snapshot)
    deliveries = snapshot.fetch("deliveries")
    raise Invalid.new(:incomplete_or_invalid_fiscal_source) unless deliveries.is_a?(Array) && deliveries.any?

    deliveries.flat_map do |delivery|
      content = delivery.fetch("content")
      fee_cents = content.fetch("fee_cents")
      raise Invalid.new(:invalid_fee) unless fee_cents.is_a?(Integer) && fee_cents >= 0
      next [] if fee_cents.zero?

      items = content.fetch("items")
      raise Invalid.new(:incomplete_or_invalid_fiscal_source) unless items.is_a?(Array) && items.any?

      lines = items.map { |item| fiscal_line!(item).merge("source_item_id" => item.fetch("id")) }
      rates = lines.map { |line| BigDecimal(line.fetch("tax_rate_percent")) }.uniq
      fee_ht = fee_base!(fee_cents, content["fee_price_basis"], rates)
      allocation = FiscalFeeAllocation.call(entries: fee_allocation_entries(lines), fee_cents: fee_ht)
      allocation.fetch(:rates).filter_map do |row|
        next unless row.fetch(:qualification_required)

        { note_id: delivery.fetch("note_id"), rate: row.fetch(:tax_rate_percent).to_s("F"),
          qualifications: row.fetch(:qualifications) }
      end
    end
  rescue FiscalFeeAllocation::Invalid => error
    raise Invalid.new(error.code), cause: error
  rescue KeyError, TypeError, ArgumentError => error
    raise Invalid.new(:incomplete_or_invalid_fiscal_source), cause: error
  end

  def self.reconcile_items!(source_id:, calculation:)
    FiscalPreparationReconciliation.call(sources: [
      { source_id:, currency: "EUR", entries: entries(calculation.fetch("lines") + calculation.fetch("fees")),
        totals: ruby_totals(calculation.fetch("totals")) }
    ])
  end

  def self.fee_choices!(choices)
    raise Invalid.new(:invalid_fee_qualification) unless choices.is_a?(Array)

    choices.each_with_object({}) do |choice, result|
      unless choice.is_a?(Hash) && choice.keys.sort == %i[delivery_note_id evidence_reference tax_legal_reference tax_rate_percent tax_treatment] &&
          choice[:delivery_note_id].is_a?(Integer) && choice[:delivery_note_id].positive? &&
          choice[:tax_rate_percent].is_a?(String) && /\A(?:0|[1-9]\d{0,2})(?:\.\d{1,4})?\z/.match?(choice[:tax_rate_percent]) &&
          (choice[:tax_legal_reference].nil? || choice[:tax_legal_reference].is_a?(String) && choice[:tax_legal_reference].length <= 500) &&
          choice[:evidence_reference].is_a?(String) &&
          choice[:evidence_reference].strip.present? && choice[:evidence_reference].length <= 500
        raise Invalid.new(:invalid_fee_qualification)
      end
      rate = BigDecimal(choice.fetch(:tax_rate_percent))
      unless FiscalRate.valid?(rate) && FiscalRate.valid_treatment?(rate, choice[:tax_treatment]) &&
          FiscalRate.valid_reference?(rate, choice[:tax_legal_reference])
        raise Invalid.new(:invalid_fee_qualification)
      end
      key = [ choice.fetch(:delivery_note_id), rate ]
      raise Invalid.new(:invalid_fee_qualification) if result.key?(key)

      result[key] = choice
    end
  end
  private_class_method :fee_choices!

  def self.fee_base!(amount, basis, rates)
    raise Invalid.new(:missing_fee_basis) unless %w[ht ttc].include?(basis)
    return amount if basis == "ht"
    raise Invalid.new(:fee_ttc_multiple_rates_requires_split) unless rates.one?
    return amount if rates.sole.zero?

    FiscalTtcConversion.call(amount_cents: amount, tax_rate_percent: rates.sole,
      tax_treatment: "taxable", tax_legal_reference: nil).fetch(:base_cents)
  end
  private_class_method :fee_base!

  def self.invoice_fees!(lines, fee_cents:, fee_basis:, note_id:, choices:)
    return [] if fee_cents.zero?

    selected = choices.select { |(source_id, _), _| source_id == note_id }
    qualifications = selected.to_h do |(_, rate), choice|
      [ rate, { tax_treatment: choice.fetch(:tax_treatment), tax_legal_reference: choice[:tax_legal_reference] } ]
    end
    fees = allocated_fees!(lines, fee_cents:, fee_basis:, qualifications:)
    selected.each_key do |key|
      row = fees.find { |entry| BigDecimal(entry.fetch("tax_rate_percent")) == key.last }
      raise Invalid.new(:unused_fee_qualification) unless row && row.fetch("qualification_origin") == "explicit"

      choices.delete(key)
    end
    fees.map do |fee|
      choice = selected[[ note_id, BigDecimal(fee.fetch("tax_rate_percent")) ]]
      { "source_note_id" => note_id }.merge(fee).merge("evidence_reference" => choice && choice.fetch(:evidence_reference))
    end
  end
  private_class_method :invoice_fees!

  def self.allocated_fees!(lines, fee_cents:, fee_basis:, qualifications:)
    rates = lines.map { |line| BigDecimal(line.fetch("tax_rate_percent")) }.uniq
    fee_ht = fee_cents.zero? ? 0 : fee_base!(fee_cents, fee_basis, rates)
    allocation_entries = fee_allocation_entries(lines)
    result = FiscalDocumentTotals.call(entries: allocation_entries, fee_cents: fee_ht, fee_qualifications: qualifications)
    allocation = result.fetch(:allocation)
    bases = allocation_entries.group_by { |entry| entry.fetch(:tax_rate_percent) }.sort.map do |rate, group|
      { "tax_rate_percent" => rate.to_s("F"), "net_ht_cents" => group.sum { |entry| entry.fetch(:net_ht_cents) },
        "gross_ht_cents" => group.sum { |entry| entry.fetch(:gross_ht_cents) } }
    end
    qualifications.each_key do |rate|
      row = allocation.fetch(:rates).find { |entry| entry.fetch(:tax_rate_percent) == rate }
      raise Invalid.new(:unused_fee_qualification) unless row && row.fetch(:qualification_required) && row.fetch(:fee_ht_cents).positive?
    end
    result.fetch(:fee_entries).map do |entry|
      rate = entry.fetch(:tax_rate_percent)
      {
        "allocation_key" => rate.to_s("F"),
        "base_cents" => entry.fetch(:base_cents), "commercial_cents" => fee_basis == "ht" ? entry.fetch(:base_cents) : fee_cents,
        "tax_rate_percent" => rate.to_s("F"), "tax_treatment" => entry.fetch(:tax_treatment),
        "tax_legal_reference" => entry[:tax_legal_reference], "item" => { "price_basis" => fee_basis },
        "calculation_version" => 1, "allocation_method" => allocation.fetch(:method).to_s, "allocation_bases" => bases,
        "qualification_origin" => qualifications.key?(rate) ? "explicit" : "derived",
        "evidence_reference" => nil
      }
    end
  end
  private_class_method :allocated_fees!

  def self.fee_allocation_entries(lines)
    lines.map do |line|
      item = line.fetch("item")
      fiscal = item.fetch("price_rule").fetch("fiscal")
      quantity = BigDecimal(line.fetch("quantity"))
      discount = fiscal["discount_unit_ht_cents"]
      {
        source_id: line.fetch("source_item_id"), quantity: line.fetch("quantity"), net_ht_cents: line.fetch("base_cents"),
        gross_ht_cents: ProductPricing.line_total_cents(price_cents: fiscal.fetch("gross_unit_ht_cents"), quantity:),
        gross_unit_ht_cents: fiscal.fetch("gross_unit_ht_cents"),
        discount_amount_cents: discount && ProductPricing.line_total_cents(price_cents: discount, quantity:),
        discount_percent: fiscal["discount_percent"] && BigDecimal(fiscal.fetch("discount_percent")),
        tax_rate_percent: BigDecimal(line.fetch("tax_rate_percent")), tax_treatment: line.fetch("tax_treatment"),
        tax_legal_reference: line["tax_legal_reference"]
      }
    end
  end
  private_class_method :fee_allocation_entries

  def self.fiscal_line!(item)
    raise Invalid.new(:invalid_fiscal_line) unless item.is_a?(Hash) && item["price_rule"].is_a?(Hash) &&
      item["price_rule"]["fiscal"].is_a?(Hash) && item["tax_rate_percent"].is_a?(String)
    discount = item["price_rule"]["fiscal"]["discount_percent"]
    raise Invalid.new(:invalid_fiscal_line) unless discount.nil? || discount.is_a?(String)

    quantity = ExactQuantity.parse(item.fetch("quantity"), fractional: UnitOfMeasure.fractional?(item.fetch("unit_code")))
    raise Invalid.new(:invalid_quantity) unless quantity.positive?
    %w[unit_price_cents line_total_cents].each do |key|
      raise Invalid.new(:invalid_cents) unless item[key].is_a?(Integer) && item[key] >= 0
    end
    fiscal = item.fetch("price_rule").fetch("fiscal")
    rate = BigDecimal(item.fetch("tax_rate_percent"))
    percent = fiscal["discount_percent"] && BigDecimal(fiscal.fetch("discount_percent"))
    rebuilt = ProductPricing.fiscal_snapshot(price_cents: item.fetch("unit_price_cents"), price_basis: item.fetch("price_basis"),
      gross_unit_ht_cents: fiscal.fetch("gross_unit_ht_cents"), discount_unit_ht_cents: fiscal["discount_unit_ht_cents"],
      discount_percent: percent, tax_rate_percent: rate, tax_treatment: item.fetch("tax_treatment"),
      tax_legal_reference: item["tax_legal_reference"])
    raise Invalid.new(:fiscal_snapshot_mismatch) unless rebuilt == fiscal
    raise Invalid.new(:commercial_mismatch) unless item.fetch("line_total_cents") ==
      ProductPricing.line_total_cents(price_cents: item.fetch("unit_price_cents"), quantity:)

    base = ProductPricing.fiscal_line_net_ht_cents(unit_price_cents: item.fetch("unit_price_cents"),
      line_total_cents: item.fetch("line_total_cents"), quantity:, fiscal_snapshot: fiscal,
      tax_rate_percent: rate, tax_treatment: item.fetch("tax_treatment"), tax_legal_reference: item["tax_legal_reference"])
    gross = fiscal.fetch("gross_unit_ht_cents")
    discount = fiscal["discount_unit_ht_cents"] || (percent ? (gross * percent / 100).round(0, BigDecimal::ROUND_HALF_UP).to_i : 0)
    raise Invalid.new(:discount_rounding_mismatch) unless
      ProductPricing.line_total_cents(price_cents: gross, quantity:) -
      ProductPricing.line_total_cents(price_cents: discount, quantity:) == base

    { "quantity" => quantity.to_s("F"), "base_cents" => base, "commercial_cents" => item.fetch("line_total_cents"),
      "tax_rate_percent" => rate.to_s("F"), "tax_treatment" => item.fetch("tax_treatment"),
      "tax_legal_reference" => item["tax_legal_reference"], "item" => item }
  end
  private_class_method :fiscal_line!

  def self.entries(lines)
    lines.map do |line|
      { base_cents: line.fetch("base_cents"), tax_rate_percent: BigDecimal(line.fetch("tax_rate_percent")),
        tax_treatment: line.fetch("tax_treatment"), tax_legal_reference: line["tax_legal_reference"] }
    end
  end
  private_class_method :entries

  def self.totals!(lines)
    totals = FiscalTaxTotals.call(entries: entries(lines))
    totals[:qualifications] = lines.group_by do |line|
      line.values_at("tax_rate_percent", "tax_treatment", "tax_legal_reference")
    end.map do |(rate, treatment, reference), group|
      { tax_rate_percent: BigDecimal(rate), tax_treatment: treatment, tax_legal_reference: reference,
        base_cents: group.sum { |line| line.fetch("base_cents") } }
    end
    JSON.parse(JSON.generate(totals.deep_transform_values { |value| value.is_a?(BigDecimal) ? value.to_s("F") : value }))
  end
  private_class_method :totals!

  def self.ruby_totals(totals)
    totals.deep_symbolize_keys.tap do |result|
      result.fetch(:rates).each { |rate| rate[:tax_rate_percent] = BigDecimal(rate.fetch(:tax_rate_percent)) }
    end
  end
  private_class_method :ruby_totals

  def self.compare_accepted!(lines, totals)
    basis = lines.map { |line| line.dig("item", "price_basis") }.uniq
    raise Invalid.new(:mixed_commercial_bases) unless basis.one?
    key = basis.sole == "ht" ? "base_cents" : "total_cents"
    raise Invalid.new(:accepted_total_mismatch) unless lines.sum { |line| line.fetch("commercial_cents") } == totals.fetch(key)
  end
  private_class_method :compare_accepted!
end
