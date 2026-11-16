module ProfessionalScenarioHelper
  def build_professional_scenario
    @seller = users(:one)
    @buyer = users(:two)
    @seller.update!(seller: true)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Ferme professionnelle")
    @seller_session = @seller.sessions.create!
    @buyer_session = @buyer.sessions.create!
    Current.session = @seller_session
    ActsAsTenant.with_tenant(@shop) do
      @customer = ProfessionalCustomer.create!(name: "Cantine des écoles", payment_terms: "Règlement convenu à réception")
      @contact = @customer.professional_contacts.create!(shop: @shop, name: "Destinataire initial",
        email_address: @buyer.email_address, functions: %w[ordering delivery billing])
      @access = @customer.professional_customer_accesses.create!(shop: @shop, user: @buyer, can_order: true)
      @product = Product.create!(name: "Pommes", unit_code: "piece", minimum_quantity: 1, quantity_step: 1, published: true)
      @product.price_rules.create!(shop: @shop, created_by: @seller, price_cents: 200)
      @product.price_rules.create!(shop: @shop, created_by: @seller, customer_type: "professional", price_cents: 151)
      ProductInventory.adjust!(product: @product, quantity: 20, movement_type: "receipt", reason: "Receipt", actor: @seller)
      point = FulfillmentPoint.create!(name: "Ferme", mode: "pickup", location: "Cour", fee_cents: 50)
      @slot = point.fulfillment_slots.create!(shop: @shop, starts_at: 2.days.from_now,
        ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 10)
      @cart = Cart.create!(user: @buyer)
      @cart.cart_items.create!(product: @product, quantity: 2)
    end
  end

  def choose_professional_context
    Current.session = @buyer_session
    ProfessionalCartContext.update!(cart: @cart, actor: @buyer, customer_id: @customer.id,
      contacts: { ordering_contact_id: @contact.id, delivery_contact_id: @contact.id, billing_contact_id: @contact.id })
  end

  def submit_professional_order
    choose_professional_context
    preview = OrderSubmission.prepare!(actor: @buyer, cart_id: @cart.id, slot_id: @slot.id)
    OrderSubmission.call(actor: @buyer, accepted_token: preview.fetch(:token))
  end

  def deliver_professional_order(order)
    Current.session = @seller_session
    OrderWorkflow.call(order_id: order.id, actor: @seller, action: "accept", idempotency_key: "accept",
      final_fulfillment: order.summary.slice("point", "slot_id", "slot"), final_fulfillment_at: @slot.starts_at.iso8601(6))
    %w[prepare mark_ready deliver].map do |action|
      OrderWorkflow.call(order_id: order.id, actor: @seller, action: action, idempotency_key: action)
    end.last
  end
end
