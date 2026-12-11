require "bigdecimal"

class FiscalTtcConversion
  class Invalid < ArgumentError; end

  class Unreconstructible < StandardError
    attr_reader :announced_cents, :reconstructed_cents, :difference_cents

    def initialize(announced_cents, reconstructed_cents)
      @announced_cents = announced_cents
      @reconstructed_cents = reconstructed_cents
      @difference_cents = reconstructed_cents - announced_cents
      super("TTC amount cannot be reconstructed: announced=#{announced_cents}, " \
        "reconstructed=#{reconstructed_cents}, difference=#{difference_cents}")
    end
  end

  def self.call(amount_cents:, tax_rate_percent:, tax_treatment:, tax_legal_reference: nil)
    raise Invalid, "Amount must be an integer number of cents" unless amount_cents.is_a?(Integer)
    raise Invalid, "Rate must be an exact supported decimal" unless FiscalRate.valid?(tax_rate_percent)
    unless FiscalRate.valid_treatment?(tax_rate_percent, tax_treatment)
      raise Invalid, "Tax treatment is incompatible with the rate"
    end
    unless FiscalRate.valid_reference?(tax_rate_percent, tax_legal_reference)
      raise Invalid, "Zero rate requires a legal reference"
    end

    base = (Rational(amount_cents * 100) / (100 + tax_rate_percent.to_r)).round(half: :up)
    tax = (BigDecimal(base) * tax_rate_percent / 100).round(0, BigDecimal::ROUND_HALF_UP).to_i
    reconstructed = base + tax
    raise Unreconstructible.new(amount_cents, reconstructed) unless reconstructed == amount_cents

    { base_cents: base, tax_cents: tax, total_cents: reconstructed }
  end
end
