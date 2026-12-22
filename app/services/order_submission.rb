class OrderSubmission
  class Changed < StandardError; end
  class Unavailable < StandardError; end
  class InvalidConfirmation < StandardError; end
  class FiscalDataUnavailable < Unavailable; end
  class FiscalPriceUnreconstructible < Unavailable
    attr_reader :announced_cents, :reconstructed_cents, :difference_cents

    def initialize(error)
      @announced_cents = error.announced_cents
      @reconstructed_cents = error.reconstructed_cents
      @difference_cents = error.difference_cents
      super("TTC line amount cannot be reconstructed")
    end
  end

  PURPOSE = "individual-order-summary-v1".freeze

  def self.prepare!(actor:, cart_id:, slot_id:, b2c_context: nil)
    new(actor).prepare!(cart_id, slot_id, b2c_context:)
  end

  def self.call(actor:, accepted_token:)
    new(actor).submit!(accepted_token)
  end

  def self.review!(actor:, cart_id:, slot_id:, token:)
    new(actor).review!(cart_id, slot_id, token)
  end

  def initialize(actor)
    @actor = actor
  end

  def prepare!(cart_id, slot_id, b2c_context: nil)
    b2c_context = BillingB2cCheckoutContext.normalize!(b2c_context)
    Order.transaction do
      authorize!
      summary, = locked_summary(cart_id, slot_id, b2c_context:)
      payload = { "key" => SecureRandom.uuid, "summary" => summary }
      { summary: summary, token: verifier.generate(payload, purpose: PURPOSE) }
    end
  end

  def submit!(token)
    raise InvalidConfirmation unless token.is_a?(String) && token.present?

    payload = verifier.verified(token, purpose: PURPOSE)
    raise InvalidConfirmation unless payload.is_a?(Hash) && payload["key"].is_a?(String) && payload["summary"].is_a?(Hash)

    accepted = payload.fetch("summary")
    b2c_context = BillingB2cCheckoutContext.normalize!(accepted["b2c_document_context"])
    digest = Digest::SHA256.hexdigest(token)
    Order.transaction(requires_new: true) do
      authorize!
      unless accepted["user_id"] == @actor.id && accepted["shop_id"] == ActsAsTenant.current_tenant.id
        raise Pundit::NotAuthorizedError
      end

      existing = Order.find_by(user_id: @actor.id, submission_key: payload.fetch("key"))
      if existing
        raise InvalidConfirmation unless ActiveSupport::SecurityUtils.secure_compare(existing.summary_digest, digest)

        BillingB2cOrderConfirmation.find_by!(order: existing).verified_bytes! if b2c_context
        next existing
      end

      summary, slot, cart, products = locked_summary(accepted["cart_id"], accepted["slot_id"], b2c_context:)
      raise Changed unless summary == accepted
      inventories = ProductInventory.where(product_id: products.keys).order(:product_id).lock.index_by(&:product_id)
      summary.fetch("items").each do |data|
        inventory = inventories[data.fetch("product_id")]
        raise Unavailable unless inventory && inventory.available_quantity >= BigDecimal(data.fetch("quantity"))
      end
      raise Unavailable unless slot.active? && slot.fulfillment_point.active? && slot.closes_at > Time.current
      occupied = Order.occupying_slot.where(fulfillment_slot_id: slot.id).count + slot.anonymized_occupancy_count
      raise Unavailable if occupied >= slot.capacity

      order = Order.create!(
        user: @actor, fulfillment_slot: slot, submission_key: payload.fetch("key"),
        summary_digest: digest, summary: summary, subtotal_cents: summary.fetch("subtotal_cents"),
        fee_price_basis: summary["fee_price_basis"],
        professional_customer_id: cart.professional_customer_id,
        group_id: summary.dig("group_context", "group_id"),
        weekly_offer_id: summary.dig("group_context", "weekly_offer_id"),
        group_delivery_id: summary.dig("group_context", "group_delivery_id"),
        group_delivery_version_id: summary.dig("group_context", "group_delivery_version_id"),
        fee_cents: summary.fetch("fee_cents"), total_cents: summary.fetch("total_cents")
      )
      summary.fetch("items").each do |data|
        product = products.fetch(data.fetch("product_id"))
        item = order.order_items.create!(
          shop: order.shop, product: product, quantity: data.fetch("quantity"),
          product_name: data.fetch("name"), unit_code: data.fetch("unit_code"),
          minimum_quantity: data.fetch("minimum_quantity"), quantity_step: data.fetch("quantity_step"),
          unit_price_cents: data.fetch("unit_price_cents"), line_total_cents: data.fetch("line_total_cents"),
          price_rule: data.fetch("price_rule"), price_basis: data["price_basis"],
          tax_rate_percent: data["tax_rate_percent"], tax_treatment: data["tax_treatment"],
          tax_legal_reference: data["tax_legal_reference"]
        )
        item.update!(stock_reservation: reserve_line!(item, inventories.fetch(item.product_id)))
      end
      order.order_events.create!(
        shop: order.shop, actor: @actor, session_id: Current.session.id, actor_role: "buyer",
        action: "submit", from_status: nil, to_status: "submitted",
        operation: summary.key?("fiscal_confirmation") ? { "fiscal_confirmation" => summary.fetch("fiscal_confirmation") } : {}
      )
      BillingB2cOrderConfirmationWorkflow.capture!(order:, actor: @actor, summary:) if b2c_context
      cart.cart_items.delete_all
      GroupDeliveryWorkflow.cohort_changed!(order.group_delivery, actor: @actor) if order.group_delivery_id
      order
    end
  end

  def review!(cart_id, slot_id, token)
    raise InvalidConfirmation unless token.is_a?(String) && token.present?

    payload = verifier.verified(token, purpose: PURPOSE)
    raise InvalidConfirmation unless payload.is_a?(Hash) && payload["summary"].is_a?(Hash)

    accepted = payload.fetch("summary")
    b2c_context = BillingB2cCheckoutContext.normalize!(accepted["b2c_document_context"])
    Order.transaction do
      authorize!
      unless accepted["user_id"] == @actor.id && accepted["shop_id"] == ActsAsTenant.current_tenant.id &&
          accepted["cart_id"].to_s == cart_id.to_s && accepted["slot_id"].to_s == slot_id.to_s
        raise InvalidConfirmation
      end
      summary, = locked_summary(cart_id, slot_id, b2c_context:)
      raise Changed unless summary == accepted

      { summary: summary, token: token }
    end
  end

  private
    def authorize!
      @actor, = OrderActorLock.call(actor: @actor)
    end

    def locked_summary(cart_id, slot_id, b2c_context: nil)
      shop = Shop.lock.find(ActsAsTenant.current_tenant.id)
      raise Unavailable if shop.closed_at?

      candidate = Cart.find_by(id: cart_id, user_id: @actor.id)
      raise Pundit::NotAuthorizedError unless candidate
      if candidate.group_delivery_id
        delivery = GroupDelivery.find(candidate.group_delivery_id)
        Group.lock.find(delivery.group_id)
        WeeklyOffer.lock.find(delivery.weekly_offer_id)
        delivery.lock!
      end
      cart = Cart.lock.find_by(id: cart_id, user_id: @actor.id)
      raise Pundit::NotAuthorizedError unless cart

      professional = ProfessionalCartContext.snapshot!(cart, @actor)
      group_context = GroupCartContext.snapshot!(cart, @actor)
      if group_context
        version = GroupDeliveryVersion.find(group_context.fetch("group_delivery_version_id"))
        raise Changed unless version.fulfillment_slot_id.to_s == slot_id.to_s
      end
      slot = FulfillmentSlot.lock.find_by(id: slot_id)
      raise Unavailable unless slot

      point = FulfillmentPoint.lock.find_by(id: slot.fulfillment_point_id)
      raise Unavailable unless point&.active? && slot.active? && slot.closes_at > Time.current
      slot.fulfillment_point = point
      cart_items = cart.cart_items.order(:product_id).lock.to_a
      raise Unavailable if cart_items.empty?

      products = Product.where(id: cart_items.map(&:product_id)).order(:id).lock.index_by(&:id)
      offered_ids = WeeklyOfferItem.where(weekly_offer_id: group_context.fetch("weekly_offer_id")).pluck(:product_id) if group_context
      items = cart_items.map do |cart_item|
        product = products[cart_item.product_id]
        raise Unavailable unless product&.sellable? && product.order_quantity_valid?(cart_item.quantity)
        raise Unavailable if offered_ids && !offered_ids.include?(product.id)

        customer_type = group_context ? "group" : (professional ? "professional" : "individual")
        rule = product.price_for(customer_type:, quantity: cart_item.quantity)
        raise Unavailable unless rule

        price_rule = {
          "id" => rule.id, "customer_type" => rule.customer_type,
          "minimum_quantity" => rule.minimum_quantity&.to_s("F"), "price_cents" => rule.price_cents
        }
        fiscal = if rule.price_basis.present?
          ProductPricing.fiscal_snapshot(price_cents: rule.price_cents, price_basis: rule.price_basis,
            gross_unit_ht_cents: rule.gross_unit_ht_cents, discount_unit_ht_cents: rule.discount_unit_ht_cents,
            discount_percent: rule.discount_percent, tax_rate_percent: product.tax_rate_percent,
            tax_treatment: product.tax_treatment, tax_legal_reference: product.tax_legal_reference)
        end
        price_rule["fiscal"] = fiscal if fiscal
        line_total = ProductPricing.line_total_cents(price_cents: rule.price_cents, quantity: cart_item.quantity)
        if fiscal
          begin
            ProductPricing.fiscal_line_net_ht_cents(unit_price_cents: rule.price_cents,
              line_total_cents: line_total, quantity: cart_item.quantity, fiscal_snapshot: fiscal,
              tax_rate_percent: product.tax_rate_percent, tax_treatment: product.tax_treatment,
              tax_legal_reference: product.tax_legal_reference)
          rescue FiscalTtcConversion::Unreconstructible => error
            raise FiscalPriceUnreconstructible, error
          end
        end
        {
          "product_id" => product.id, "name" => product.name, "quantity" => cart_item.quantity.to_s("F"),
          "unit_code" => product.unit_code, "minimum_quantity" => product.minimum_quantity.to_s("F"),
          "quantity_step" => product.quantity_step.to_s("F"), "unit_price_cents" => rule.price_cents,
          "line_total_cents" => line_total,
          "price_basis" => rule.price_basis, "tax_rate_percent" => product.tax_rate_percent&.to_s("F"),
          "tax_treatment" => product.tax_treatment, "tax_legal_reference" => product.tax_legal_reference,
          "price_rule" => price_rule
        }
      end
      subtotal = items.sum { |item| item.fetch("line_total_cents") }
      summary = {
        "user_id" => @actor.id, "shop_id" => shop.id, "cart_id" => cart.id, "slot_id" => slot.id,
        "point" => { "id" => point.id, "mode" => point.mode, "name" => point.name, "location" => point.location,
          "instructions" => point.instructions },
        "slot" => {
          "starts_at" => slot.starts_at.iso8601(6), "ends_at" => slot.ends_at.iso8601(6),
          "closes_at" => slot.closes_at.iso8601(6), "capacity" => slot.capacity
        },
        "items" => items, "subtotal_cents" => subtotal, "fee_cents" => point.fee_cents,
        "fee_price_basis" => point.fee_price_basis,
        "total_cents" => subtotal + point.fee_cents
      }
      summary["b2c_document_context"] = b2c_context if b2c_context
      summary["professional"] = professional if professional
      if group_context
        summary.merge!(version.fulfillment)
        summary["group_context"] = group_context
      end
      begin
        FiscalAccountingReport.validate_commercial_summary!(summary:)
        if Rails.configuration.x.fiscal_confirmation_enabled
          summary["fiscal_confirmation"] = FiscalAccountingReport.confirmation(summary:)
        end
      rescue FiscalAccountingReport::Mismatch => error
        if error.field == :fiscal_total_cents
          raise FiscalPriceUnreconstructible, FiscalTtcConversion::Unreconstructible.new(error.expected, error.actual)
        end
        raise FiscalDataUnavailable, error.message
      rescue FiscalAccountingReport::Invalid => error
        raise FiscalDataUnavailable, error.message
      end
      [ summary, slot, cart, products ]
    end

    def reserve_line!(item, inventory)
      inventory.update!(reserved_quantity: inventory.reserved_quantity + item.quantity)
      reservation = inventory.stock_reservations.create!(
        shop: item.shop, product: item.product, actor: @actor,
        idempotency_key: "order:#{item.order_id}:line:#{item.id}", quantity: item.quantity, status: "reserved"
      )
      inventory.stock_movements.create!(
        shop: item.shop, product: item.product, stock_reservation: reservation, actor: @actor,
        movement_type: "reservation", quantity: item.quantity, on_hand_delta: 0, reason: "Stock reserved"
      )
      reservation
    end

    def verifier
      Rails.application.message_verifier(PURPOSE)
    end
end
