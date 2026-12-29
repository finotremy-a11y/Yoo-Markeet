class ProductPricing
  PRICE_PATTERN = /\A\d+(?:[.,]\d{1,2})?\z/
  PERCENT_PATTERN = /\A\d+(?:[.,]\d{1,4})?\z/
  MAX_PRICE_CENTS = 2_147_483_647
  PRICE_SCOPES = {
    "base" => [ nil, nil ],
    "individual" => [ "individual", nil ],
    "professional" => [ "professional", nil ],
    "group" => [ "group", nil ],
    "quantity" => [ nil, :quantity ],
    "individual_quantity" => [ "individual", :quantity ],
    "professional_quantity" => [ "professional", :quantity ],
    "group_quantity" => [ "group", :quantity ]
  }.freeze

  def self.parse_price_cents(value)
    text = value.to_s
    raise ArgumentError, "Price must have at most two decimal places" unless PRICE_PATTERN.match?(text)

    cents = (BigDecimal(text.tr(",", ".")) * 100).to_i
    raise ArgumentError, "Price exceeds the supported range" if cents > MAX_PRICE_CENTS

    cents
  end

  def self.parse_discount_percent(value)
    parse_optional_percent(value)
  end

  def self.incomplete_fiscal_rule_ids(product:)
    product.price_rules.select { |rule| rule.superseded_at.nil? }.filter_map do |rule|
      begin
        fiscal_snapshot(price_cents: rule.price_cents, price_basis: rule.price_basis,
          gross_unit_ht_cents: rule.gross_unit_ht_cents, discount_unit_ht_cents: rule.discount_unit_ht_cents,
          discount_percent: rule.discount_percent, tax_rate_percent: product.tax_rate_percent,
          tax_treatment: product.tax_treatment, tax_legal_reference: product.tax_legal_reference)
        nil
      rescue ArgumentError, FiscalTtcConversion::Unreconstructible
        rule.id
      end
    end
  end

  def self.line_total_cents(price_cents:, quantity:)
    unless price_cents.is_a?(Integer) && price_cents.between?(0, MAX_PRICE_CENTS)
      raise ArgumentError, "Unit price must be a nonnegative amount in cents"
    end

    amount = ExactQuantity.parse(quantity)
    raise ArgumentError, "Quantity must be positive" unless amount.positive?

    (amount * price_cents).round(0, BigDecimal::ROUND_HALF_UP).to_i
  end

  def self.replace_rules!(product:, values:, actor:)
    authorize_actor!(product, actor)
    raise ArgumentError, "Invalid price rules" unless values.is_a?(Hash)

    normalized_rules = PRICE_SCOPES.keys.filter_map do |key|
      amount = values[key]
      scope = PRICE_SCOPES.fetch(key)
      next if amount.blank?

      price_cents = parse_price_cents(amount)
      fiscal_attributes = fiscal_attributes(product:, price_cents:, values:, key:)
      type, minimum_quantity = scope
      minimum_quantity = ExactQuantity.parse(values["#{key}_minimum_quantity"],
        fractional: UnitOfMeasure.fractional?(product.unit_code)) if minimum_quantity == :quantity
      raise ArgumentError, "Minimum quantity is required" if scope.last == :quantity && !minimum_quantity&.positive?
      raise ArgumentError, "Price threshold must follow the product quantity rules" if minimum_quantity && !product.order_quantity_valid?(minimum_quantity)

      [ type, minimum_quantity, price_cents, fiscal_attributes ]
    end

    product.with_lock do
      product.price_rules.active.update_all(superseded_at: Time.current, updated_at: Time.current)
      normalized_rules.each do |customer_type, minimum_quantity, price_cents, fiscal_attributes|
        product.price_rules.create!(
          shop: product.shop, created_by: actor, customer_type: customer_type,
          minimum_quantity: minimum_quantity, price_cents: price_cents, **fiscal_attributes
        )
      end
    end
  end

  def self.replace_base!(product:, value:, actor:)
    authorize_actor!(product, actor)
    price_cents = parse_price_cents(value)
    product.with_lock do
      product.price_rules.active.where(customer_type: nil, minimum_quantity: nil)
        .update_all(superseded_at: Time.current, updated_at: Time.current)
      product.price_rules.create!(shop: product.shop, created_by: actor, price_cents: price_cents)
    end
  end

  def self.price_for(product:, customer_type:, quantity:, active_price_rules: nil)
    raise ArgumentError, "Unknown customer type" unless ProductPriceRule::CUSTOMER_TYPES.include?(customer_type)
    raise ArgumentError, "Quantity does not meet the product rules" unless product.order_quantity_valid?(quantity)

    amount = ExactQuantity.parse(quantity, fractional: UnitOfMeasure.fractional?(product.unit_code))
    rules = active_price_rules || product.price_rules.active.where(customer_type: [ nil, customer_type ]).to_a
    validate_active_rules!(product: product, rules: rules) if active_price_rules
    rules.select { |rule|
      (rule.customer_type.nil? || rule.customer_type == customer_type) &&
        (rule.minimum_quantity.nil? || rule.minimum_quantity <= amount)
    }.max_by { |rule|
      [ rule.customer_type == customer_type ? 1 : 0, rule.minimum_quantity.nil? ? 0 : 1, rule.minimum_quantity || 0 ]
    }
  end

  def self.validate_active_rules!(product:, rules:)
    unless rules.is_a?(Array) && rules.all? { |rule|
      rule.is_a?(ProductPriceRule) && rule.product_id == product.id &&
        rule.shop_id == product.shop_id && rule.superseded_at.nil?
    }
      raise ArgumentError, "Active price rules must belong to the product and shop"
    end
  end

  def self.fiscal_attributes(product:, price_cents:, values:, key:)
    attributes = {
      price_basis: values["#{key}_basis"].presence,
      gross_unit_ht_cents: parse_optional_price_cents(values["#{key}_gross_ht"]),
      discount_unit_ht_cents: parse_optional_price_cents(values["#{key}_discount_ht"]),
      discount_percent: parse_optional_percent(values["#{key}_discount_percent"])
    }
    return {} if attributes.values.all?(&:nil?)

    validate_fiscal_values!(price_cents:, attributes:, tax_rate_percent: product.tax_rate_percent,
      tax_treatment: product.tax_treatment, tax_legal_reference: product.tax_legal_reference)
    attributes
  end
  private_class_method :fiscal_attributes

  def self.fiscal_snapshot(price_cents:, price_basis:, gross_unit_ht_cents:, discount_unit_ht_cents:,
      discount_percent:, tax_rate_percent:, tax_treatment:, tax_legal_reference:)
    attributes = {
      price_basis:, gross_unit_ht_cents:, discount_unit_ht_cents:, discount_percent:
    }
    validate_fiscal_values!(price_cents:, attributes:, tax_rate_percent:, tax_treatment:, tax_legal_reference:)
    {
      "version" => 1, "price_basis" => price_basis, "price_cents" => price_cents,
      "gross_unit_ht_cents" => gross_unit_ht_cents, "discount_unit_ht_cents" => discount_unit_ht_cents,
      "discount_percent" => discount_percent&.to_s("F"), "tax_rate_percent" => tax_rate_percent.to_s("F"),
      "tax_treatment" => tax_treatment, "tax_legal_reference" => tax_legal_reference
    }
  end

  def self.fiscal_line_net_ht_cents(unit_price_cents:, line_total_cents:, quantity:, fiscal_snapshot:,
      tax_rate_percent:, tax_treatment:, tax_legal_reference:)
    raise ArgumentError, "Fiscal price snapshot is required" unless fiscal_snapshot.is_a?(Hash)

    return line_total_cents if fiscal_snapshot.fetch("price_basis") == "ht"
    raise ArgumentError, "Unknown fiscal price basis" unless fiscal_snapshot.fetch("price_basis") == "ttc"

    unit = FiscalTtcConversion.call(amount_cents: unit_price_cents, tax_rate_percent:, tax_treatment:,
      tax_legal_reference:)
    line = FiscalTtcConversion.call(amount_cents: line_total_cents, tax_rate_percent:, tax_treatment:,
      tax_legal_reference:)
    expected_base = line_total_cents(price_cents: unit.fetch(:base_cents), quantity:)
    return line.fetch(:base_cents) if line.fetch(:base_cents) == expected_base

    expected_tax = (BigDecimal(expected_base) * tax_rate_percent / 100).round(0, BigDecimal::ROUND_HALF_UP).to_i
    raise FiscalTtcConversion::Unreconstructible.new(line_total_cents, expected_base + expected_tax)
  end

  def self.validate_fiscal_values!(price_cents:, attributes:, tax_rate_percent:, tax_treatment:, tax_legal_reference:)
    unless attributes[:price_basis].in?(%w[ht ttc]) &&
        attributes[:gross_unit_ht_cents].is_a?(Integer) &&
        attributes[:gross_unit_ht_cents].between?(0, MAX_PRICE_CENTS)
      raise ArgumentError, "Fiscal price basis and gross HT unit price are required"
    end
    raise ArgumentError, "A price cannot have both discount forms" if
      attributes[:discount_unit_ht_cents] && attributes[:discount_percent]

    rate = tax_rate_percent
    unless FiscalRate.valid?(rate) && FiscalRate.valid_treatment?(rate, tax_treatment) &&
        FiscalRate.valid_reference?(rate, tax_legal_reference)
      raise ArgumentError, "Complete product tax metadata is required for a fiscal price"
    end
    amount_discount = attributes[:discount_unit_ht_cents]
    percent_discount = attributes[:discount_percent]
    unless amount_discount.nil? || amount_discount.is_a?(Integer) && amount_discount >= 0
      raise ArgumentError, "Invalid unit discount amount"
    end
    unless percent_discount.nil? || percent_discount.is_a?(BigDecimal) && percent_discount.finite? &&
        percent_discount.between?(0, 100) && (percent_discount * 10_000).frac.zero?
      raise ArgumentError, "Invalid discount percentage"
    end
    gross = attributes.fetch(:gross_unit_ht_cents)
    discount = if attributes[:discount_unit_ht_cents]
      attributes.fetch(:discount_unit_ht_cents)
    elsif attributes[:discount_percent]
      (BigDecimal(gross) * attributes.fetch(:discount_percent) / 100).round(0, BigDecimal::ROUND_HALF_UP).to_i
    else
      0
    end
    raise ArgumentError, "Discount exceeds gross HT price" if discount > gross

    net_ht = gross - discount
    if attributes.fetch(:price_basis) == "ht"
      raise ArgumentError, "Net HT price does not match the entered price" unless price_cents == net_ht
    else
      converted = FiscalTtcConversion.call(amount_cents: price_cents, tax_rate_percent: rate,
        tax_treatment:, tax_legal_reference:)
      raise ArgumentError, "Net TTC price does not match gross HT and discount" unless converted.fetch(:base_cents) == net_ht
    end
  rescue FiscalTtcConversion::Invalid, FiscalTtcConversion::Unreconstructible => error
    raise ArgumentError, "TTC price cannot be reconstructed: #{error.message}"
  end

  def self.parse_optional_price_cents(value)
    return if value.blank?

    parse_price_cents(value)
  end
  private_class_method :parse_optional_price_cents

  def self.parse_optional_percent(value)
    return if value.blank?
    text = value.to_s
    raise ArgumentError, "Discount percentage must have at most four decimals" unless PERCENT_PATTERN.match?(text)

    percent = BigDecimal(text.tr(",", "."))
    raise ArgumentError, "Discount percentage must be between zero and one hundred" unless percent.between?(0, 100)

    percent
  end
  private_class_method :parse_optional_percent

  def self.authorize_actor!(product, actor)
    unless actor&.active? && Current.session&.user_id == actor.id && ActsAsTenant.current_tenant&.id == product.shop_id &&
        (product.shop.user_id == actor.id || ShopAccess.staff_allows?(user: actor, shop: product.shop, permission: :catalog))
      raise Pundit::NotAuthorizedError
    end
  end
  private_class_method :authorize_actor!
end
