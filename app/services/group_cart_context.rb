class GroupCartContext
  def self.update!(cart:, actor:, delivery_id:)
    Cart.transaction do
      user, = OrderActorLock.call(actor:)
      shop = Shop.lock.find(ActsAsTenant.current_tenant.id)
      raise OrderSubmission::Unavailable if shop.closed_at?

      delivery = nil
      if delivery_id.present?
        candidate = GroupDelivery.find(delivery_id)
        Group.lock.find(candidate.group_id)
        delivery = GroupDelivery.lock.find(candidate.id)
        WeeklyOffer.lock.find(delivery.weekly_offer_id)
      end
      cart = Cart.lock.find_by(id: cart.id, user_id: user.id, shop_id: shop.id)
      raise Pundit::NotAuthorizedError unless cart

      cart.group_delivery = delivery
      snapshot!(cart, user)
      ProfessionalCartContext.snapshot!(cart, user)
      cart.save!
      cart
    end
  end

  def self.snapshot!(cart, actor)
    return unless cart.group_delivery_id

    delivery = GroupDelivery.find(cart.group_delivery_id)
    group = delivery.group
    offer = delivery.weekly_offer
    membership = group.group_memberships.active.find_by(user_id: actor.id)
    unless group.status == "active" && membership && delivery.status == "confirmed" &&
        offer.status == "published" && offer.orders_close_at > Time.current &&
        WeeklyOfferTarget.exists?(weekly_offer_id: offer.id, group_id: group.id)
      raise OrderSubmission::Unavailable
    end
    version = delivery.current_version
    unless version && version.fulfillment_slot.active? && version.fulfillment_slot.closes_at > Time.current &&
        version.fulfillment_slot.fulfillment_point.active?
      raise OrderSubmission::Unavailable
    end
    current = FulfillmentSnapshot.call(slot: version.fulfillment_slot, point: version.fulfillment_slot.fulfillment_point)
    raise OrderSubmission::Unavailable unless current == version.fulfillment

    {
      "group_id" => group.id, "group_name" => group.name, "weekly_offer_id" => offer.id,
      "offer_title" => offer.title, "offer_revision" => offer.revision,
      "group_delivery_id" => delivery.id, "group_delivery_version_id" => version.id,
      "delivery_version" => version.number, "customer_type" => "group",
      "final_fulfillment_at" => version.final_fulfillment_at.iso8601(6)
    }
  end
end
