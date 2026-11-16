require "test_helper"
require_relative "../support/group_order_test_setup"

class GroupDeliveryWorkflowTest < ActiveSupport::TestCase
  include GroupOrderTestSetup

  setup { build_group_order_scenario }
  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "a group choice is explicit, uses group price and preserves professional authorization" do
    cart = Cart.create!(user: @buyer)
    cart.cart_items.create!(product: @product, quantity: 1)
    Current.session = @buyer_session
    customer = ProfessionalCustomer.create!(name: "Organisation")
    access = customer.professional_customer_accesses.create!(shop: @shop, user: @buyer, can_order: true)
    ProfessionalCartContext.update!(cart: cart, actor: @buyer, customer_id: customer.id, contacts: {})
    individual = OrderSubmission.prepare!(actor: @buyer, cart_id: cart.id, slot_id: @slot.id)
    assert_equal 150, individual.fetch(:summary).fetch("items").sole.fetch("unit_price_cents")
    assert_nil cart.reload.group_delivery_id

    GroupCartContext.update!(cart: cart, actor: @buyer, delivery_id: @delivery.id)
    assert_raises(OrderSubmission::Changed) { OrderSubmission.call(actor: @buyer, accepted_token: individual.fetch(:token)) }
    preview = OrderSubmission.prepare!(actor: @buyer, cart_id: cart.id, slot_id: @slot.id)
    assert_equal 120, preview.fetch(:summary).fetch("items").sole.fetch("unit_price_cents")
    access.update!(can_order: false)
    assert_raises(OrderSubmission::Unavailable) { OrderSubmission.call(actor: @buyer, accepted_token: preview.fetch(:token)) }
    assert_empty Order.all
    assert_empty StockReservation.all
    access.update!(can_order: true)
    order = OrderSubmission.call(actor: @buyer, accepted_token: preview.fetch(:token))
    assert_equal [ @group.id, @offer.id, @delivery.id, @delivery.current_version_id ],
      order.attributes.values_at("group_id", "weekly_offer_id", "group_delivery_id", "group_delivery_version_id")
    assert_equal 120, order.order_items.sole.unit_price_cents
    assert_equal customer.id, order.professional_customer_id
    assert_equal @group.id, order.summary.fetch("group_context").fetch("group_id")
  end

  test "selection checks membership, ownership and tenant without clearing the cart" do
    Current.session = @outsider_session
    cart = Cart.create!(user: @outsider)
    cart.cart_items.create!(product: @product, quantity: 1)
    assert_raises(OrderSubmission::Unavailable) { GroupCartContext.update!(cart: cart, actor: @outsider, delivery_id: @delivery.id) }
    Current.session = @buyer_session
    assert_raises(Pundit::NotAuthorizedError) { GroupCartContext.update!(cart: cart, actor: @buyer, delivery_id: @delivery.id) }
    own = Cart.create!(user: @buyer)
    own.cart_items.create!(product: @product, quantity: 1)
    GroupCartContext.update!(cart: own, actor: @buyer, delivery_id: @delivery.id)
    GroupCartContext.update!(cart: own, actor: @buyer, delivery_id: nil)
    assert_nil own.reload.group_delivery_id
    assert_equal 1, own.cart_items.count
    other_application = SellerApplication.create!(user: @outsider, status: "accepted")
    @outsider.update!(seller: true)
    other_shop = Shop.create!(user: @outsider, seller_application: other_application, name: "Other tenant")
    ActsAsTenant.with_tenant(other_shop) do
      assert_raises(ActiveRecord::RecordNotFound) do
        GroupCartContext.update!(cart: own, actor: @buyer, delivery_id: @delivery.id)
      end
    end
    assert_nil own.reload.group_delivery_id
  end

  test "membership in two groups never selects one implicitly and switching invalidates the signed summary" do
    Current.session = @seller_session
    another_group = GroupWorkflow.create!(actor: @seller, shop: @shop, name: "Second group",
      invitation_email: @buyer.email_address,
      consent_attributes: { representative_name: "Representative", representative_role: "Director", confirmation_channel: "Email" })
    Current.session = @buyer_session
    GroupWorkflow.accept_invitation!(actor: @buyer, token: invitation_token)
    GroupWorkflow.update_group!(actor: @buyer, group: another_group, attributes: { fulfillment_point_id: @point.id })
    Current.session = @seller_session
    offer = WeeklyOffer.create!(created_by: @seller, title: "Second offer", body: "Selection",
      week_starts_on: Date.current.beginning_of_week, orders_close_at: 1.day.from_now)
    offer.weekly_offer_items.create!(shop: @shop, product: @product)
    offer.weekly_offer_targets.create!(shop: @shop, group: another_group)
    WeeklyOffer.where(id: offer.id).update_all(status: "published", published_at: Time.current)
    other_delivery = GroupDeliveryWorkflow.create!(actor: @seller, group: another_group,
      weekly_offer_id: offer.id, slot_id: @slot.id, final_at: @slot.starts_at.iso8601(6))
    Current.session = @buyer_session
    cart = Cart.create!(user: @buyer)
    cart.cart_items.create!(product: @product, quantity: 1)
    assert_nil cart.group_delivery_id
    GroupCartContext.update!(cart: cart, actor: @buyer, delivery_id: @delivery.id)
    preview = OrderSubmission.prepare!(actor: @buyer, cart_id: cart.id, slot_id: @slot.id)
    GroupCartContext.update!(cart: cart, actor: @buyer, delivery_id: other_delivery.id)
    assert_raises(OrderSubmission::Changed) { OrderSubmission.call(actor: @buyer, accepted_token: preview.fetch(:token)) }
    fresh = OrderSubmission.prepare!(actor: @buyer, cart_id: cart.id, slot_id: @slot.id)
    order = OrderSubmission.call(actor: @buyer, accepted_token: fresh.fetch(:token))
    assert_equal another_group.id, order.group_id
    assert_equal other_delivery.id, order.group_delivery_id
    assert_equal 120, order.order_items.sole.unit_price_cents
  end

  test "seller point selection alone cannot authorize a new planning" do
    point = FulfillmentPoint.create!(name: "Alternative", mode: "pickup", location: "Elsewhere")
    slot = make_slot(point, 5, 10)
    Current.session = @seller_session
    GroupWorkflow.update_group!(actor: @seller, group: @group, attributes: { fulfillment_point_id: point.id })
    assert_raises(GroupDeliveryWorkflow::InvalidAction) do
      GroupDeliveryWorkflow.create!(actor: @seller, group: @group, weekly_offer_id: @offer.id,
        slot_id: slot.id, final_at: slot.starts_at.iso8601(6))
    end

    choose_point(@point)
    choose_point(point)
    Current.session = @seller_session
    assert GroupDeliveryWorkflow.create!(actor: @seller, group: @group, weekly_offer_id: @offer.id,
      slot_id: slot.id, final_at: slot.starts_at.iso8601(6)).persisted?
  end

  test "private delivery snapshots are filtered from actual SQL and mail delivery logs" do
    order = submit_group_order(@buyer)
    output = StringIO.new
    original_mail_logger = ActionMailer::Base.logger
    original_sql_logger = ActiveRecord::Base.logger
    logger = ActiveSupport::Logger.new(output, level: :debug)
    ActionMailer::Base.logger = logger
    ActiveRecord::Base.logger = logger
    propose_group_change
    notification = OrderNotification.find_by!(order_id: order.id, kind: "propose_group_delivery")
    OrderNotificationEmailJob.perform_now(@shop.id, notification.id)
    assert notification.reload.email_delivered_at
    assert_includes ActionMailer::Base.deliveries.last.body.decoded, @point.location
    assert_includes output.string, "[FILTERED]"
    assert_not_includes output.string, @point.location
    assert_not_includes output.string, "Change of route"
  ensure
    ActionMailer::Base.logger = original_mail_logger
    ActiveRecord::Base.logger = original_sql_logger
  end

  test "unanimous pickup to delivery restarts ready orders without accepting pending orders or changing fees" do
    ready = submit_group_order(@buyer)
    pending = submit_group_order(@member)
    %w[accept prepare mark_ready mark_paid].each { |action| seller_order_action(ready, action) }
    inventory = @product.inventory.reload.attributes.slice("on_hand_quantity", "reserved_quantity", "allocated_quantity")
    delivery_point = FulfillmentPoint.create!(name: "Delivery", mode: "delivery", location: "Collective address", fee_cents: 900)
    delivery_slot = make_slot(delivery_point, 5, 10)
    choose_point(delivery_point)
    proposal = propose_group_change(slot: delivery_slot)
    answer_group_change(proposal, ready, @buyer)
    assert_equal "ready", ready.reload.status
    answer_group_change(proposal, pending, @member)
    assert_equal "preparing", ready.reload.status
    assert_equal "submitted", pending.reload.status
    assert_nil pending.confirmed_fulfillment
    assert_equal [ 50, 50 ], [ ready.fee_cents, pending.fee_cents ]
    assert_equal "paid", ready.payment_status
    assert_equal inventory, @product.inventory.reload.attributes.slice("on_hand_quantity", "reserved_quantity", "allocated_quantity")
    event = ready.order_events.find_by!(action: "group_delivery_changed")
    assert_equal [ "ready", "preparing" ], [ event.from_status, event.to_status ]
    assert_raises(OrderWorkflow::InvalidTransition) { seller_order_action(ready, "deliver") }
    seller_order_action(ready, "dispatch")
    assert_equal "in_delivery", ready.reload.status
  end

  test "an occupied closed slot can change its time unanimously without consuming another place" do
    order = submit_group_order(@buyer)
    @slot.update!(closes_at: Time.current - 1.second, capacity: 1)
    Current.session = @seller_session
    proposal = GroupDeliveryWorkflow.propose!(actor: @seller, delivery: @delivery, target_slot_id: @slot.id,
      final_at: @slot.starts_at + 30.minutes, reason: "New common time", idempotency_key: SecureRandom.uuid)
    answer_group_change(proposal, order, @buyer)
    assert_equal "applied", proposal.reload.status
    assert_equal @slot.id, order.reload.fulfillment_slot_id
    assert_equal @slot.starts_at + 30.minutes, order.group_delivery_version.final_fulfillment_at
    assert_equal 1, Order.occupying_slot.where(fulfillment_slot_id: @slot.id).count
  end

  test "partial consent and silence do not mutate submitted orders; denial closes without moving" do
    first = submit_group_order(@buyer)
    second = submit_group_order(@member)
    initial = [ first.summary.deep_dup, second.summary.deep_dup ]
    proposal = propose_group_change
    assert_equal [ first.id, second.id ].sort, proposal.group_delivery_responses.pluck(:order_id).sort
    answer_group_change(proposal, first, @buyer)
    assert_equal "pending", proposal.reload.status
    assert_equal @slot.id, first.reload.fulfillment_slot_id
    assert_equal @slot.id, second.reload.fulfillment_slot_id
    assert_equal "submitted", first.status
    assert_nil first.confirmed_fulfillment
    answer_group_change(proposal, second, @member, "denied")
    assert_equal "denied", proposal.reload.status
    assert_equal initial, [ first.reload.summary, second.reload.summary ]
    assert_equal [ @slot.id, @slot.id ], [ first.fulfillment_slot_id, second.fulfillment_slot_id ]
    assert_equal BigDecimal("2"), @product.inventory.reload.reserved_quantity
  end

  test "unanimity changes submitted terms without seller acceptance or financial and stock changes" do
    first = submit_group_order(@buyer)
    second = submit_group_order(@member)
    seller_order_action(second, "accept")
    original = first.summary.deep_dup
    before = [ first.total_cents, first.fee_cents, first.payment_status, @product.inventory.reload.attributes.slice("reserved_quantity", "allocated_quantity") ]
    proposal = propose_group_change(key: "same-operation")
    assert_equal proposal.id, propose_group_change(key: "same-operation").id
    answer_group_change(proposal, first, @buyer)
    answer_group_change(proposal, second, @member)
    assert_equal "applied", proposal.reload.status
    assert_equal @target_slot.id, @delivery.reload.current_version.fulfillment_slot_id
    assert_equal @delivery.current_version_id, first.reload.group_delivery_version_id
    assert_equal @delivery.current_version_id, second.reload.group_delivery_version_id
    assert_equal "submitted", first.status
    assert_nil first.confirmed_fulfillment
    assert_equal original, first.summary
    assert_equal before, [ first.total_cents, first.fee_cents, first.payment_status, @product.inventory.reload.attributes.slice("reserved_quantity", "allocated_quantity") ]
    assert_raises(OrderWorkflow::InvalidTransition) do
      seller_order_action(first, "accept", final_fulfillment: original.slice("point", "slot_id", "slot"),
        final_fulfillment_at: @slot.starts_at.iso8601(6))
    end
    seller_order_action(first, "accept")
    assert_equal @target_slot.starts_at, first.reload.confirmed_fulfillment_at
    assert_equal "accepted", first.status
    assert_equal 1, first.order_events.where(action: "group_delivery_changed").count
    assert_equal 1, second.order_events.where(action: "group_delivery_changed").count
    assert_equal [ @buyer.id, @member.id ].sort,
      OrderNotification.where(order_id: [ first.id, second.id ], kind: "group_delivery_changed").pluck(:recipient_id).sort
  end

  test "a new submission or a changed point makes previous consents obsolete" do
    first = submit_group_order(@buyer)
    proposal = propose_group_change
    second = submit_group_order(@member)
    assert_equal "voided", proposal.reload.status
    assert_raises(GroupDeliveryWorkflow::Changed) { answer_group_change(proposal, first, @buyer) }
    replacement = propose_group_change
    assert_equal [ first.id, second.id ].sort, replacement.group_delivery_responses.pluck(:order_id).sort
    answer_group_change(replacement, first, @buyer)
    new_point = FulfillmentPoint.create!(name: "New point", mode: "pickup", location: "New address")
    choose_point(new_point)
    assert_equal "voided", replacement.reload.status
    assert_raises(GroupDeliveryWorkflow::Changed) { answer_group_change(replacement, second, @member) }
    assert_equal @slot.id, first.reload.fulfillment_slot_id
    assert_equal @slot.id, second.reload.fulfillment_slot_id
  end

  test "former members retain personal consent rights and another buyer cannot answer" do
    first = submit_group_order(@buyer)
    second = submit_group_order(@member)
    proposal = propose_group_change
    Current.session = @member_session
    GroupWorkflow.leave!(actor: @member, membership: @group.group_memberships.find_by!(user: @member))
    assert_equal "pending", proposal.reload.status
    assert_raises(Pundit::NotAuthorizedError) { answer_group_change(proposal, first, @member) }
    answer_group_change(proposal, second, @member)
    answer_group_change(proposal, first, @buyer)
    assert_equal "applied", proposal.reload.status
    assert_equal @target_slot.id, second.reload.fulfillment_slot_id
  end

  test "refusal, cancellation and delivery invalidate the previous cohort" do
    %w[refuse cancel deliver].each do |termination|
      order = submit_group_order(@buyer)
      if termination == "deliver"
        %w[accept prepare mark_ready].each { |action| seller_order_action(order, action) }
      end
      proposal = propose_group_change
      case termination
      when "refuse"
        seller_order_action(order, "refuse", reason_code: "other", reason: "Unavailable")
      when "cancel"
        Current.session = @buyer_session
        request = OrderWorkflow.call(order_id: order.id, actor: @buyer, action: "request_cancellation",
          idempotency_key: SecureRandom.uuid).order_cancellation_request
        seller_order_action(order, "accept_cancellation", cancellation_request_id: request.id)
      when "deliver"
        seller_order_action(order, "deliver")
      end
      assert_equal "voided", proposal.reload.status
      assert_raises(GroupDeliveryWorkflow::Changed) { answer_group_change(proposal, order, @buyer) }
      assert_equal @slot.id, order.reload.fulfillment_slot_id
      assert_equal 1, @delivery.group_delivery_versions.count
    end
  end

  test "seller withdrawal closes the proposal without moving orders or consuming capacity" do
    order = submit_group_order(@buyer)
    proposal = propose_group_change
    Current.session = @seller_session
    GroupDeliveryWorkflow.withdraw!(actor: @seller, proposal: proposal)
    assert_equal "withdrawn", proposal.reload.status
    assert_equal @slot.id, order.reload.fulfillment_slot_id
    assert_equal "reserved", order.order_items.sole.stock_reservation.reload.status
    assert OrderNotification.exists?(order_id: order.id, kind: "withdraw_group_delivery", recipient_id: @buyer.id)
    assert_raises(GroupDeliveryWorkflow::InvalidAction) { answer_group_change(proposal, order, @buyer) }
  end

  test "capacity shortage and a failure during the lot leave all orders and the final answer unchanged" do
    first = submit_group_order(@buyer)
    second = submit_group_order(@member)
    @target_slot.update!(capacity: 1)
    proposal = propose_group_change
    answer_group_change(proposal, first, @buyer)
    assert_raises(GroupDeliveryWorkflow::InvalidAction) { answer_group_change(proposal, second, @member) }
    assert_equal "pending", proposal.group_delivery_responses.find_by!(order: second).decision
    assert_equal [ @slot.id, @slot.id ], [ first.reload.fulfillment_slot_id, second.reload.fulfillment_slot_id ]
    assert_equal 1, @delivery.group_delivery_versions.count
    @target_slot.update!(capacity: 2)
    assert_raises(GroupDeliveryWorkflow::Changed) { answer_group_change(proposal, second, @member) }
    assert_equal "voided", proposal.reload.status
    assert_equal [ "accepted", "pending" ],
      proposal.group_delivery_responses.order(:order_id).pluck(:decision)
    assert_raises(GroupDeliveryWorkflow::Changed) { answer_group_change(proposal, first, @buyer) }

    replacement = propose_group_change
    assert_equal [ "pending", "pending" ], replacement.group_delivery_responses.order(:order_id).pluck(:decision)
    answer_group_change(replacement, first, @buyer)
    order_ids = [ first.id, second.id ]
    order_fields = %w[status fulfillment_slot_id group_delivery_version_id fulfillment_revision confirmed_fulfillment
      confirmed_fulfillment_at summary subtotal_cents fee_cents total_cents payment_status]
    original_orders = [ first, second ].map { |order| order.reload.attributes.slice(*order_fields) }
    original_responses = replacement.group_delivery_responses.order(:id).pluck(:id, :decision, :responded_at)
    original_events = OrderEvent.where(order_id: order_ids).order(:id).pluck(:id)
    original_notifications = OrderNotification.where(order_id: order_ids).order(:id).pluck(:id)
    original_version_id = @delivery.reload.current_version_id
    original_stock = @product.inventory.reload.attributes.slice("on_hand_quantity", "reserved_quantity", "allocated_quantity")
    failing_order_id = second.id
    fail_second = ->(event) { throw :abort if event.action == "group_delivery_changed" && event.order_id == failing_order_id }
    OrderEvent.set_callback(:create, :before, fail_second)
    begin
      assert_raises(ActiveRecord::RecordNotSaved) { answer_group_change(replacement, second, @member) }
    ensure
      OrderEvent.skip_callback(:create, :before, fail_second)
    end
    assert_equal "voided", proposal.reload.status
    assert_equal "pending", replacement.reload.status
    assert_nil replacement.resolved_at
    assert_equal original_responses, replacement.group_delivery_responses.order(:id).pluck(:id, :decision, :responded_at)
    assert_equal original_orders, [ first, second ].map { |order| order.reload.attributes.slice(*order_fields) }
    assert_equal original_events, OrderEvent.where(order_id: order_ids).order(:id).pluck(:id)
    assert_equal original_notifications, OrderNotification.where(order_id: order_ids).order(:id).pluck(:id)
    assert_equal original_stock, @product.inventory.reload.attributes.slice(*original_stock.keys)
    assert_equal original_version_id, @delivery.reload.current_version_id
    assert_equal 1, @delivery.group_delivery_versions.count
  end

  test "individual fulfillment changes and a mode switch after dispatch cannot bypass the collective protocol" do
    delivery_point = FulfillmentPoint.create!(name: "Delivery", mode: "delivery", location: "Address")
    choose_point(delivery_point)
    delivery_slot = make_slot(delivery_point, 5, 10)
    Current.session = @seller_session
    delivery = GroupDeliveryWorkflow.create!(actor: @seller, group: @group, weekly_offer_id: @offer.id,
      slot_id: delivery_slot.id, final_at: delivery_slot.starts_at.iso8601(6))
    @delivery, @slot = delivery, delivery_slot
    order = submit_group_order(@buyer)
    seller_order_action(order, "accept")
    assert_raises(OrderWorkflow::InvalidTransition) do
      seller_order_action(order, "propose_fulfillment_change", target_slot_id: @target_slot.id,
        final_fulfillment_at: @target_slot.starts_at.iso8601(6), reason: "Individual bypass")
    end
    seller_order_action(order, "prepare")
    seller_order_action(order, "dispatch")
    choose_point(@point)
    assert_raises(GroupDeliveryWorkflow::InvalidAction) { propose_group_change }
    assert_equal "in_delivery", order.reload.status
    assert_equal delivery_slot.id, order.fulfillment_slot_id
  end
end
