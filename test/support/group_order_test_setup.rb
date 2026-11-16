module GroupOrderTestSetup
  def build_group_order_scenario
    suffix = SecureRandom.hex(8)
    @seller = User.create!(email_address: "group-seller-#{suffix}@example.com", password: "password",
      email_verified_at: Time.current, seller: true)
    @buyer = User.create!(email_address: "group-buyer-#{suffix}@example.com", password: "password",
      email_verified_at: Time.current)
    @member = User.create!(email_address: "group-member-#{suffix}@example.com", password: "password",
      email_verified_at: Time.current)
    @outsider = User.create!(email_address: "group-outsider-#{suffix}@example.com", password: "password",
      email_verified_at: Time.current)
    @application = SellerApplication.create!(user: @seller, status: "accepted")
    @shop = Shop.create!(user: @seller, seller_application: @application, name: "Group order shop")
    @seller_session, @buyer_session, @member_session, @outsider_session =
      [ @seller, @buyer, @member, @outsider ].map { |user| user.sessions.create! }
    ActsAsTenant.current_tenant = @shop
    Current.session = @seller_session
    @product = Product.create!(name: "Apples", unit_code: "piece", minimum_quantity: 1, quantity_step: 1, published: true)
    ProductPricing.replace_rules!(product: @product, actor: @seller,
      values: { "base" => "2.00", "professional" => "1.50", "group" => "1.20" })
    ProductInventory.adjust!(product: @product, quantity: 50, movement_type: "receipt", reason: "Receipt", actor: @seller)
    @point = FulfillmentPoint.create!(name: "Common point", mode: "pickup", location: "Private address", fee_cents: 50)
    @slot = make_slot(@point, 3, 20)
    @target_slot = make_slot(@point, 4, 20)
    @group = GroupWorkflow.create!(actor: @seller, shop: @shop, name: "Group",
      invitation_email: @buyer.email_address,
      consent_attributes: { representative_name: "Representative", representative_role: "Director", confirmation_channel: "Email" })
    Current.session = @buyer_session
    GroupWorkflow.accept_invitation!(actor: @buyer, token: invitation_token)
    GroupWorkflow.invite!(actor: @buyer, group: @group, email: @member.email_address, role: "member")
    Current.session = @member_session
    GroupWorkflow.accept_invitation!(actor: @member, token: invitation_token)
    Current.session = @buyer_session
    GroupWorkflow.update_group!(actor: @buyer, group: @group, attributes: { fulfillment_point_id: @point.id })
    Current.session = @seller_session
    @offer = WeeklyOffer.create!(created_by: @seller, title: "Weekly offer", body: "Selection",
      week_starts_on: Date.current.beginning_of_week, orders_close_at: 1.day.from_now)
    @offer.weekly_offer_items.create!(shop: @shop, product: @product)
    @offer.weekly_offer_targets.create!(shop: @shop, group: @group)
    WeeklyOffer.where(id: @offer.id).update_all(status: "published", published_at: Time.current)
    @offer.reload
    @delivery = GroupDeliveryWorkflow.create!(actor: @seller, group: @group, weekly_offer_id: @offer.id,
      slot_id: @slot.id, final_at: @slot.starts_at.iso8601(6))
  end

  def make_slot(point, days, capacity)
    start = days.days.from_now.beginning_of_hour
    point.fulfillment_slots.create!(shop: @shop, starts_at: start, ends_at: start + 2.hours,
      closes_at: 1.day.from_now, capacity: capacity)
  end

  def invitation_token
    ActionMailer::Base.deliveries.last.body.decoded.match(%r{/group-invitations\?token=([A-Za-z0-9_-]+)})&.captures&.first ||
      raise("Invitation token missing")
  end

  def session_for(user)
    { @seller.id => @seller_session, @buyer.id => @buyer_session,
      @member.id => @member_session, @outsider.id => @outsider_session }.fetch(user.id)
  end

  def prepare_group_order(user)
    Current.session = session_for(user)
    cart = Cart.find_or_create_by!(user: user)
    cart.cart_items.create!(product: @product, quantity: 1) if cart.cart_items.empty?
    GroupCartContext.update!(cart: cart, actor: user, delivery_id: @delivery.id)
    OrderSubmission.prepare!(actor: user, cart_id: cart.id, slot_id: @slot.id)
  end

  def submit_group_order(user)
    preview = prepare_group_order(user)
    OrderSubmission.call(actor: user, accepted_token: preview.fetch(:token))
  end

  def propose_group_change(slot: @target_slot, key: SecureRandom.uuid)
    Current.session = @seller_session
    GroupDeliveryWorkflow.propose!(actor: @seller, delivery: @delivery, target_slot_id: slot.id,
      final_at: slot.starts_at.iso8601(6), reason: "Change of route", idempotency_key: key)
  end

  def answer_group_change(proposal, order, user, decision = "accepted")
    Current.session = session_for(user)
    GroupDeliveryWorkflow.respond!(actor: user, proposal: proposal, order_id: order.id, decision: decision)
  end

  def seller_order_action(order, action, **options)
    Current.session = @seller_session
    if action == "accept"
      options[:final_fulfillment] ||= order.reload.group_delivery_version.fulfillment
      options[:final_fulfillment_at] ||= order.group_delivery_version.final_fulfillment_at.iso8601(6)
    end
    OrderWorkflow.call(order_id: order.id, actor: @seller, action: action, idempotency_key: SecureRandom.uuid, **options)
  end

  def choose_point(point)
    Current.session = @buyer_session
    GroupWorkflow.update_group!(actor: @buyer, group: @group, attributes: { fulfillment_point_id: point.id })
  end

  def destroy_group_order_scenario
    Current.reset
    ActsAsTenant.without_tenant do
      id = @shop.id
      [ OrderNotification, OrderPaymentRecord, OrderEvent, GroupDeliveryResponse, OrderCancellationRequest,
        OrderFulfillmentProposal, OrderPriceProposal, OrderItem, Order, StockMovement, StockReservation,
        CartItem, Cart ].each { |model| model.where(shop_id: id).delete_all }
      GroupDelivery.where(shop_id: id).update_all(status: "draft", current_version_id: nil)
      GroupDeliveryVersion.where(shop_id: id).update_all(group_delivery_proposal_id: nil)
      GroupDeliveryProposal.where(shop_id: id).delete_all
      GroupDeliveryVersion.where(shop_id: id).delete_all
      GroupDelivery.where(shop_id: id).delete_all
      [ WeeklyOfferEvent, WeeklyOfferItem, WeeklyOfferTarget, WeeklyOffer, GroupNotification, GroupInvitation,
        GroupConsent, GroupEvent, GroupMembership, GroupRequest, Group, ProductInventory, ProductPriceRule,
        Product, FulfillmentSlot, FulfillmentPoint, FulfillmentConfigurationEvent ].each { |model| model.where(shop_id: id).delete_all }
      @shop.delete
    end
    [ @seller, @buyer, @member, @outsider ].each { |user| user.sessions.delete_all }
    @application.delete
    [ @seller, @buyer, @member, @outsider ].each(&:destroy!)
    ActsAsTenant.current_tenant = nil
  end
end
