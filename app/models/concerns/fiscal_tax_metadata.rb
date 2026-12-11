module FiscalTaxMetadata
  extend ActiveSupport::Concern

  included do
    validates :tax_treatment, inclusion: { in: %w[taxable exempt] }, allow_nil: true
    validate :valid_tax_rate_metadata
  end

  private
    def valid_tax_rate_metadata
      value = tax_rate_percent_before_type_cast
      return if value.nil?

      text = case value
      when String then value
      when Integer then value.to_s
      when BigDecimal then value.to_s("F")
      end
      rate = BigDecimal(text, exception: false) if text && text.length <= 100
      unless FiscalRate.valid?(rate)
        errors.add(:tax_rate_percent, :invalid)
        return
      end

      errors.add(:tax_rate_percent, :invalid) if tax_treatment == "exempt" && !rate.zero?
    end
end
