class ExactQuantity
  class Invalid < ArgumentError; end

  PATTERN = /\A-?\d+(?:\.\d{1,3})?\z/
  MAX_ABSOLUTE = BigDecimal("999999999.999")

  def self.parse(value, fractional: true, allow_negative: false)
    text = case value
    when String then value
    when Integer then value.to_s
    when BigDecimal then value.to_s("F")
    else raise Invalid, "Quantity must be an exact decimal"
    end
    raise Invalid, "Quantity uses mixed decimal separators" if text.include?(",") && text.include?(".")
    text = text.tr(",", ".")
    raise Invalid, "Quantity must have at most three decimal places" unless PATTERN.match?(text)
    raise Invalid, "Quantity cannot be negative" if !allow_negative && text.start_with?("-")

    quantity = BigDecimal(text)
    raise Invalid, "Quantity exceeds the supported range" if quantity.abs > MAX_ABSOLUTE
    raise Invalid, "Quantity must be a whole number for this unit" if !fractional && !quantity.frac.zero?

    quantity
  end

  def self.valid_for_product?(product, value)
    return false unless product.unit_code.in?(UnitOfMeasure.codes)
    return false unless product.minimum_quantity && product.quantity_step

    quantity = parse(value, fractional: UnitOfMeasure.fractional?(product.unit_code))
    minimum = parse(product.minimum_quantity, fractional: UnitOfMeasure.fractional?(product.unit_code))
    step = parse(product.quantity_step, fractional: UnitOfMeasure.fractional?(product.unit_code))
    quantity.positive? && minimum.positive? && step.positive? && quantity >= minimum && ((quantity - minimum) % step).zero?
  rescue Invalid
    false
  end

  def self.format(value)
    text = value.to_d.to_s("F")
    return text unless text.include?(".")

    text.sub(/0+\z/, "").sub(/\.\z/, "")
  end
end
