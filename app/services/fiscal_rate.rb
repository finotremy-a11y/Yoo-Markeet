class FiscalRate
  def self.valid?(rate)
    rate.is_a?(BigDecimal) && rate.finite? && rate.between?(0, 100) &&
      (rate * 10_000).frac.zero?
  end

  def self.valid_treatment?(rate, treatment)
    %w[taxable exempt].include?(treatment) && (treatment != "exempt" || rate.zero?)
  end

  def self.valid_reference?(rate, reference)
    !rate.zero? || (reference.is_a?(String) && !reference.strip.empty?)
  end
end
