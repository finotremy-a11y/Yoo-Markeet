class CartEstimate
  Line = Data.define(:unit_price_cents, :line_total_cents, :price_basis, :status, :quantity)
  Result = Data.define(:lines, :subtotal_cents, :price_basis, :status)

  def self.call(cart:, actor:, items:, visible_ids:)
    new(cart:, actor:, items:, visible_ids:).call
  end

  def initialize(cart:, actor:, items:, visible_ids:)
    @cart, @actor, @items = cart, actor, items
    @visible_ids = visible_ids.to_set
  end

  def call
    context = pricing_context
    lines = {}
    subtotal = 0
    bases = Set.new
    complete = true
    count = 0

    @items.includes(product: [ :shop, :inventory ]).find_in_batches do |batch|
      product_ids = batch.map(&:product_id)
      rules = ProductPriceRule.active.where(product_id: product_ids).to_a.group_by(&:product_id)
      offered_ids = if context && context[:offer_id]
        WeeklyOfferItem.where(weekly_offer_id: context[:offer_id], product_id: product_ids).pluck(:product_id).to_set
      end
      batch.each do |item|
        line = estimate_line(item, context, rules.fetch(item.product_id, []), offered_ids).with(quantity: item.quantity)
        lines[item.id] = line if @visible_ids.include?(item.id)
        count += 1
        complete &&= line.status == :available && line.price_basis.in?(%w[ht ttc])
        bases.add(line.price_basis) if line.price_basis.present?
        subtotal += line.line_total_cents if line.line_total_cents
      end
    end

    status = if !@visible_ids.subset?(lines.keys.to_set)
      :incomplete
    elsif count.zero?
      :empty
    elsif !complete
      :incomplete
    elsif bases.size != 1
      :mixed_basis
    else
      :available
    end
    Result.new(lines:, subtotal_cents: status == :available ? subtotal : nil,
      price_basis: status == :available ? bases.first : nil, status:)
  end

  private
    def pricing_context
      Cart.transaction do
        professional = ProfessionalCartContext.snapshot!(@cart, @actor)
        group = GroupCartContext.snapshot!(@cart, @actor)
        { customer_type: group ? "group" : (professional ? "professional" : "individual"),
          offer_id: group&.fetch("weekly_offer_id") }
      end
    rescue OrderSubmission::Unavailable
      nil
    end

    def estimate_line(item, context, rules, offered_ids)
      product = item.product
      return unavailable(:context_unavailable) unless context
      return unavailable(:unavailable) unless product.sellable?(active_price_rules: rules)
      return unavailable(:quantity_invalid) unless product.order_quantity_valid?(item.quantity)
      return unavailable(:unavailable) if offered_ids && !offered_ids.include?(product.id)

      rule = product.price_for(customer_type: context.fetch(:customer_type), quantity: item.quantity,
        active_price_rules: rules)
      return unavailable(:price_unavailable) unless rule

      total = ProductPricing.line_total_cents(price_cents: rule.price_cents, quantity: item.quantity)
      if rule.price_basis.present?
        begin
          fiscal = ProductPricing.fiscal_snapshot(price_cents: rule.price_cents, price_basis: rule.price_basis,
            gross_unit_ht_cents: rule.gross_unit_ht_cents, discount_unit_ht_cents: rule.discount_unit_ht_cents,
            discount_percent: rule.discount_percent, tax_rate_percent: product.tax_rate_percent,
            tax_treatment: product.tax_treatment, tax_legal_reference: product.tax_legal_reference)
          ProductPricing.fiscal_line_net_ht_cents(unit_price_cents: rule.price_cents, line_total_cents: total,
            quantity: item.quantity, fiscal_snapshot: fiscal, tax_rate_percent: product.tax_rate_percent,
            tax_treatment: product.tax_treatment, tax_legal_reference: product.tax_legal_reference)
        rescue ArgumentError, FiscalTtcConversion::Unreconstructible
          return Line.new(unit_price_cents: rule.price_cents, line_total_cents: nil,
            price_basis: rule.price_basis, status: :price_unavailable, quantity: item.quantity)
        end
      end
      status = if product.inventory.nil?
        :stock_unknown
      elsif product.inventory.available_quantity < item.quantity
        :stock_insufficient
      else
        :available
      end
      Line.new(unit_price_cents: rule.price_cents, line_total_cents: total,
        price_basis: rule.price_basis, status:, quantity: item.quantity)
    end

    def unavailable(status)
      Line.new(unit_price_cents: nil, line_total_cents: nil, price_basis: nil, status:, quantity: nil)
    end
end
