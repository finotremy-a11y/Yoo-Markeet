class FiscalDocumentTotals
  class Invalid < ArgumentError
    attr_reader :code, :rate

    def initialize(code, rate = nil)
      @code = code
      @rate = rate
      super("Invalid fiscal document: #{code}#{rate.nil? ? '' : " (rate #{rate.to_s('F')})"}")
    end
  end

  def self.call(entries:, fee_cents:, fee_qualifications: {})
    raise Invalid.new(:invalid_qualifications) unless fee_qualifications.is_a?(Hash)

    raise Invalid.new(:missing_entries) unless entries.is_a?(Array) && entries.any?

    zero_price_lines = entries.each_with_index.filter_map do |entry, index|
      zero_price_line!(entry, index) if entry.is_a?(Hash) && entry[:net_ht_cents] == 0
    end
    ids = zero_price_lines.map { |line| line.fetch(:source_id).to_s }
    raise Invalid.new(:duplicate_zero_price_source) unless ids.uniq.size == ids.size

    gross_bases = zero_price_lines.to_h { |line| [ line.fetch(:entry_index), line.fetch(:gross_ht_cents) ] }
    allocation_entries = entries.each_with_index.map do |entry, index|
      if gross_bases.key?(index) && entry[:gross_ht_cents].nil?
        entry.merge(gross_ht_cents: gross_bases.fetch(index))
      else
        entry
      end
    end
    allocation = FiscalFeeAllocation.call(entries: allocation_entries, fee_cents: fee_cents)
    rates = allocation.fetch(:rates)
    unless fee_qualifications.keys.all? { |rate| FiscalRate.valid?(rate) && rates.any? { |row| row[:tax_rate_percent] == rate } }
      raise Invalid.new(:invalid_qualifications)
    end

    product_entries = entries.map do |entry|
      { base_cents: entry.fetch(:net_ht_cents), tax_rate_percent: entry.fetch(:tax_rate_percent),
        tax_treatment: entry.fetch(:tax_treatment), tax_legal_reference: entry[:tax_legal_reference] }
    end
    fee_entries = rates.filter_map do |row|
      amount = row.fetch(:fee_ht_cents)
      next if amount.zero?

      rate = row.fetch(:tax_rate_percent)
      candidates = row.fetch(:qualifications)
      qualification = if fee_qualifications.key?(rate)
        fee_qualifications.fetch(rate)
      elsif candidates.one? && !rate.zero?
        candidates.first
      end
      unless qualification.is_a?(Hash) && FiscalRate.valid_treatment?(rate, qualification[:tax_treatment]) &&
          FiscalRate.valid_reference?(rate, qualification[:tax_legal_reference]) &&
          (candidates.empty? || candidates.include?(qualification.slice(:tax_treatment, :tax_legal_reference)))
        raise Invalid.new(:fee_qualification_required, rate)
      end

      { base_cents: amount, tax_rate_percent: rate, tax_treatment: qualification[:tax_treatment],
        tax_legal_reference: qualification[:tax_legal_reference] }
    end
    { allocation: allocation, fee_entries: fee_entries, zero_price_lines: zero_price_lines,
      totals: FiscalTaxTotals.call(entries: product_entries + fee_entries) }
  end

  def self.zero_price_line!(entry, index)
    id = entry[:source_id]
    unless (id.is_a?(Integer) && id.positive?) || (id.is_a?(String) && id.present?)
      raise Invalid.new(:missing_zero_price_source)
    end
    gross = entry[:gross_unit_ht_cents]
    unless gross.is_a?(Integer) && gross >= 0
      raise Invalid.new(:missing_zero_price_gross)
    end
    begin
      quantity = ExactQuantity.parse(entry[:quantity])
    rescue ExactQuantity::Invalid
      raise Invalid.new(:invalid_zero_price_quantity)
    end
    raise Invalid.new(:invalid_zero_price_quantity) unless quantity.positive?

    gross_base = (gross * quantity).round(0, BigDecimal::ROUND_HALF_UP).to_i
    if !entry[:gross_ht_cents].nil? && entry[:gross_ht_cents] != gross_base
      raise Invalid.new(:inconsistent_zero_price_gross)
    end
    amount = entry[:discount_amount_cents]
    percent = entry[:discount_percent]
    if amount.nil? && percent.nil?
      raise Invalid.new(:missing_zero_price_discount)
    end
    if !amount.nil? && (!amount.is_a?(Integer) || amount.negative?)
      raise Invalid.new(:invalid_zero_price_discount)
    end
    if !percent.nil? && !(percent.is_a?(BigDecimal) && percent.finite? && percent.between?(0, 100))
      raise Invalid.new(:invalid_zero_price_discount)
    end

    { source_id: id, entry_index: index, quantity: quantity, gross_unit_ht_cents: gross, gross_ht_cents: gross_base,
      discount_amount_cents: amount, discount_percent: percent }
  end
  private_class_method :zero_price_line!
end
