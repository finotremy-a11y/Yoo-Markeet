class ProductPricing
  PRICE_PATTERN = /\A\d+(?:[.,]\d{1,2})?\z/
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
      type, minimum_quantity = scope
      minimum_quantity = ExactQuantity.parse(values["#{key}_minimum_quantity"],
        fractional: UnitOfMeasure.fractional?(product.unit_code)) if minimum_quantity == :quantity
      raise ArgumentError, "Minimum quantity is required" if scope.last == :quantity && !minimum_quantity&.positive?
      raise ArgumentError, "Price threshold must follow the product quantity rules" if minimum_quantity && !product.order_quantity_valid?(minimum_quantity)

      [ type, minimum_quantity, price_cents ]
    end

    product.with_lock do
      product.price_rules.active.update_all(superseded_at: Time.current, updated_at: Time.current)
      normalized_rules.each do |customer_type, minimum_quantity, price_cents|
        product.price_rules.create!(
          shop: product.shop, created_by: actor, customer_type: customer_type,
          minimum_quantity: minimum_quantity, price_cents: price_cents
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

  def self.price_for(product:, customer_type:, quantity:)
    raise ArgumentError, "Unknown customer type" unless ProductPriceRule::CUSTOMER_TYPES.include?(customer_type)
    raise ArgumentError, "Quantity does not meet the product rules" unless product.order_quantity_valid?(quantity)

    amount = ExactQuantity.parse(quantity, fractional: UnitOfMeasure.fractional?(product.unit_code))
    rules = product.price_rules.active
    rules.where(customer_type: customer_type).where("minimum_quantity <= ?", amount)
      .order(minimum_quantity: :desc).first ||
      rules.find_by(customer_type: customer_type, minimum_quantity: nil) ||
      rules.where(customer_type: nil).where("minimum_quantity <= ?", amount)
        .order(minimum_quantity: :desc).first ||
      rules.find_by(customer_type: nil, minimum_quantity: nil)
  end

  def self.authorize_actor!(product, actor)
    unless actor&.active? && Current.session&.user_id == actor.id && ActsAsTenant.current_tenant&.id == product.shop_id &&
        (product.shop.user_id == actor.id || ShopAccess.staff_allows?(user: actor, shop: product.shop, permission: :catalog))
      raise Pundit::NotAuthorizedError
    end
  end
  private_class_method :authorize_actor!
end
