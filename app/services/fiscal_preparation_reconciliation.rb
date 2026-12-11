class FiscalPreparationReconciliation
  class Invalid < ArgumentError
    attr_reader :code, :source_id

    def initialize(code, source_id = nil)
      @code = code
      @source_id = source_id
      super("Invalid fiscal preparation: #{code}#{source_id.nil? ? '' : " (source #{source_id})"}")
    end
  end

  class Mismatch < StandardError
    attr_reader :source_id, :rate, :field, :expected, :actual, :difference

    def initialize(source_id:, rate:, field:, expected:, actual:)
      @source_id = source_id
      @rate = rate
      @field = field
      @expected = expected
      @actual = actual
      @difference = actual - expected
      super("Fiscal reconciliation mismatch: source=#{source_id.inspect}, rate=#{rate&.to_s('F')}, " \
        "field=#{field}, expected=#{expected}, actual=#{actual}, difference=#{difference}")
    end
  end

  FIELDS = %i[base_cents tax_cents total_cents].freeze
  private_constant :FIELDS

  def self.call(sources:)
    raise Invalid.new(:missing_sources) unless sources.is_a?(Array) && sources.any?

    ids = {}
    currency = nil
    entries = []
    sums = Hash.new { |hash, rate| hash[rate] = FIELDS.to_h { |field| [ field, 0 ] } }
    sources.each do |source|
      raise Invalid.new(:invalid_source) unless source.is_a?(Hash)

      id = source[:source_id]
      unless (id.is_a?(Integer) && id.positive?) || (id.is_a?(String) && id.present?)
        raise Invalid.new(:invalid_source_id)
      end
      raise Invalid.new(:duplicate_source, id) if ids.key?(id.to_s)

      ids[id.to_s] = true
      code = source[:currency]
      raise Invalid.new(:invalid_currency, id) unless code.is_a?(String) && /\A[A-Z]{3}\z/.match?(code)
      raise Invalid.new(:currency_mismatch, id) if currency && currency != code

      currency = code
      computed = source_totals!(source, id)
      recorded = recorded_rates!(source[:totals], id)
      computed_rates = computed.fetch(:rates).index_by { |row| row.fetch(:tax_rate_percent) }
      raise Invalid.new(:rate_set_mismatch, id) unless recorded.keys.sort == computed_rates.keys.sort

      recorded.each do |rate, amounts|
        compare!(amounts, computed_rates.fetch(rate), source_id: id, rate: rate)
        FIELDS.each { |field| sums[rate][field] += amounts.fetch(field) }
      end
      compare!(source.fetch(:totals), computed, source_id: id, rate: nil)
      entries.concat(source.fetch(:entries))
    end

    preparation = FiscalTaxTotals.call(entries: entries)
    preparation.fetch(:rates).each do |row|
      rate = row.fetch(:tax_rate_percent)
      compare!(sums.fetch(rate), row, source_id: nil, rate: rate)
    end
    preparation.merge(currency: currency)
  end

  def self.source_totals!(source, id)
    FiscalTaxTotals.call(entries: source[:entries])
  rescue FiscalTaxTotals::Invalid => error
    raise Invalid.new(error.code, id), cause: error
  end
  private_class_method :source_totals!

  def self.recorded_rates!(totals, id)
    raise Invalid.new(:invalid_totals, id) unless totals.is_a?(Hash) && totals[:rates].is_a?(Array)
    raise Invalid.new(:invalid_totals, id) unless FIELDS.all? { |field| totals[field].is_a?(Integer) }

    totals[:rates].each_with_object({}) do |row, result|
      raise Invalid.new(:invalid_totals, id) unless row.is_a?(Hash)

      rate = row[:tax_rate_percent]
      unless FiscalRate.valid?(rate) && FIELDS.all? { |field| row[field].is_a?(Integer) } && !result.key?(rate)
        raise Invalid.new(:invalid_totals, id)
      end
      result[rate] = row
    end
  end
  private_class_method :recorded_rates!

  def self.compare!(expected, actual, source_id:, rate:)
    FIELDS.each do |field|
      next if expected.fetch(field) == actual.fetch(field)

      raise Mismatch.new(source_id: source_id, rate: rate, field: field,
        expected: expected.fetch(field), actual: actual.fetch(field))
    end
  end
  private_class_method :compare!
end
