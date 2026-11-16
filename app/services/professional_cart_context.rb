class ProfessionalCartContext
  def self.snapshot!(cart, actor)
    return if cart.professional_customer_id.nil?

    customer = ProfessionalCustomer.lock.find_by(id: cart.professional_customer_id, archived_at: nil)
    access = customer&.professional_customer_accesses&.lock&.find_by(user_id: actor.id)
    raise OrderSubmission::Unavailable unless access&.allows?(:can_order)

    recipients = {}
    { "ordering" => cart.ordering_contact_id, "delivery" => cart.delivery_contact_id, "billing" => cart.billing_contact_id }.each do |function, id|
      next if id.nil?

      contact = customer.professional_contacts.available.lock.find_by(id: id)
      raise OrderSubmission::Unavailable unless contact&.functions&.include?(function)

      recipients[function] = contact.recipient_snapshot
    end
    {
      "customer_id" => customer.id, "name" => customer.name, "reference" => customer.reference,
      "commercial_terms" => customer.commercial_terms, "payment_terms" => customer.payment_terms,
      "instructions" => customer.instructions, "recipients" => recipients
    }
  end

  def self.update!(cart:, actor:, customer_id:, contacts:)
    Cart.transaction do
      user = User.lock("FOR NO KEY UPDATE").find(actor.id)
      raise Pundit::NotAuthorizedError unless user.may_perform?(:order) && Current.session&.user_id == user.id
      raise Pundit::NotAuthorizedError unless Session.lock.exists?(id: Current.session.id, user_id: user.id)

      shop = Shop.lock.find(cart.shop_id)
      raise OrderSubmission::Unavailable if shop.closed_at?
      cart = Cart.lock.find(cart.id)
      raise Pundit::NotAuthorizedError unless cart.user_id == user.id && cart.shop_id == ActsAsTenant.current_tenant&.id

      cart.assign_attributes(professional_customer_id: customer_id,
        ordering_contact_id: contacts[:ordering_contact_id], delivery_contact_id: contacts[:delivery_contact_id],
        billing_contact_id: contacts[:billing_contact_id])
      snapshot!(cart, user)
      cart.save!
    end
  end
end
