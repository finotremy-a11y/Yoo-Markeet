require "bigdecimal"

class FiscalTaxTotals
  class Invalid < ArgumentError
    attr_reader :code, :index

    def initialize(code, index = nil)
      @code = code
      @index = index
      super("Invalid fiscal tax input: #{code}#{index.nil? ? '' : " (entry #{index})"}")
    end
  end

  def self.call(entries:)
    raise Invalid.new(:missing_entries) unless entries.is_a?(Array) && entries.any?

    bases = Hash.new(0)
    entries.each_with_index do |entry, index|
      raise Invalid.new(:invalid_entry, index) unless entry.is_a?(Hash)

      base = entry[:base_cents]
      rate = entry[:tax_rate_percent]
      treatment = entry[:tax_treatment]
      raise Invalid.new(:invalid_base, index) unless base.is_a?(Integer)
      raise Invalid.new(:invalid_rate, index) unless FiscalRate.valid?(rate)
      unless FiscalRate.valid_treatment?(rate, treatment)
        raise Invalid.new(:invalid_treatment, index)
      end
      unless FiscalRate.valid_reference?(rate, entry[:tax_legal_reference])
        raise Invalid.new(:missing_zero_rate_reference, index)
      end

      bases[rate] += base
    end

    rates = bases.sort.map do |rate, base|
      tax = (BigDecimal(base) * rate / 100).round(0, BigDecimal::ROUND_HALF_UP).to_i
      { tax_rate_percent: rate, base_cents: base, tax_cents: tax, total_cents: base + tax }
    end
    {
      rates: rates,
      base_cents: rates.sum { |row| row.fetch(:base_cents) },
      tax_cents: rates.sum { |row| row.fetch(:tax_cents) },
      total_cents: rates.sum { |row| row.fetch(:total_cents) }
    }
  end
end
