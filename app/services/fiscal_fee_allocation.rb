class FiscalFeeAllocation
  class Invalid < ArgumentError
    attr_reader :code, :index

    def initialize(code, index = nil)
      @code = code
      @index = index
      super("Invalid fiscal fee allocation: #{code}#{index.nil? ? '' : " (entry #{index})"}")
    end
  end

  def self.call(fee_cents:, entries:)
    raise Invalid.new(:invalid_fee) unless fee_cents.is_a?(Integer) && fee_cents >= 0
    raise Invalid.new(:missing_entries) unless entries.is_a?(Array) && entries.any?

    rates = {}
    entries.each_with_index do |entry, index|
      raise Invalid.new(:invalid_entry, index) unless entry.is_a?(Hash)

      rate = entry[:tax_rate_percent]
      raise Invalid.new(:invalid_rate, index) unless FiscalRate.valid?(rate)
      unless FiscalRate.valid_treatment?(rate, entry[:tax_treatment]) &&
          FiscalRate.valid_reference?(rate, entry[:tax_legal_reference])
        raise Invalid.new(:invalid_qualification, index)
      end
      base = entry[:net_ht_cents]
      raise Invalid.new(:invalid_net_base, index) unless base.is_a?(Integer) && base >= 0

      group = rates[rate] ||= { net: 0, gross: 0, gross_known: true, qualifications: [] }
      group[:net] += base
      gross = entry[:gross_ht_cents]
      if gross.nil?
        group[:gross_known] = false
      elsif !gross.is_a?(Integer) || gross < base
        raise Invalid.new(:invalid_gross_base, index)
      else
        group[:gross] += gross
      end
      qualification = { tax_treatment: entry[:tax_treatment], tax_legal_reference: entry[:tax_legal_reference] }
      group[:qualifications] |= [ qualification ]
    end

    basis = rates.values.sum { |group| group.fetch(:net) }
    method = :net
    weights = rates.transform_values { |group| group.fetch(:net) }
    if basis.zero? && fee_cents.positive?
      if rates.one?
        method = :single_rate
        weights = rates.transform_values { 1 }
      else
        raise Invalid.new(:missing_gross_base) unless rates.values.all? { |group| group.fetch(:gross_known) }

        weights = rates.transform_values { |group| group.fetch(:gross) }
        method = :gross
        if weights.values.sum.zero?
          method = :fallback_20
          weights = { BigDecimal("20") => 1 }
        end
      end
    end

    shares = if fee_cents.zero?
      weights.transform_values { 0 }
    else
      allocate(fee_cents, weights)
    end
    {
      method: method,
      rates: shares.sort.map do |rate, amount|
        qualifications = if method == :fallback_20
          [ { tax_treatment: "taxable", tax_legal_reference: nil } ]
        else
          rates.fetch(rate).fetch(:qualifications)
        end
        { tax_rate_percent: rate, fee_ht_cents: amount, qualifications: qualifications,
          qualification_required: amount.positive? && (rate.zero? || qualifications.size != 1) }
      end
    }
  end

  def self.allocate(amount, weights)
    total = weights.values.sum
    shares = {}
    remainders = weights.map do |rate, weight|
      share, remainder = (amount * weight).divmod(total)
      shares[rate] = share
      [ rate, weight, remainder ]
    end
    remaining = amount - shares.values.sum
    remainders.sort_by { |rate, weight, remainder| [ -remainder, -weight, -rate ] }
      .first(remaining).each { |rate, _, _| shares[rate] += 1 }
    shares
  end
  private_class_method :allocate
end
