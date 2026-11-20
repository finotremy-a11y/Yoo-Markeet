require "test_helper"
require "timeout"
require_relative "../support/group_order_test_setup"

class GroupDeliveryConcurrencyTest < ActiveSupport::TestCase
  include GroupOrderTestSetup
  include ActiveJob::TestHelper
  self.use_transactional_tests = false

  setup { build_group_order_scenario }
  teardown { destroy_group_order_scenario }

  test "private notifications persist per order and email jobs are enqueued only after commit" do
    first = submit_group_order(@buyer)
    second = submit_group_order(@member)
    assert_no_enqueued_jobs only: OrderNotificationEmailJob do
      GroupDelivery.transaction do
        propose_group_change
        raise ActiveRecord::Rollback
      end
    end
    assert_empty OrderNotification.where(order_id: [ first.id, second.id ], kind: "propose_group_delivery")
    assert_enqueued_jobs 2, only: OrderNotificationEmailJob do
      propose_group_change
    end
    notifications = OrderNotification.where(order_id: [ first.id, second.id ], kind: "propose_group_delivery").order(:order_id)
    assert_equal [ [ first.id, @buyer.id ], [ second.id, @member.id ] ], notifications.pluck(:order_id, :recipient_id)
    notifications.each do |notification|
      assert_enqueued_with(job: OrderNotificationEmailJob, args: [ @shop.id, notification.id ])
    end
  end

  test "an individual and a group order compete for the last slot place" do
    mixed_submission_race(capacity: 1, stock: 50)
  end

  test "an individual and a group order compete for the last stock unit" do
    mixed_submission_race(capacity: 2, stock: 1)
  end

  test "simultaneous final answers and replays apply one version exactly once" do
    first = submit_group_order(@buyer)
    second = submit_group_order(@member)
    proposal = propose_group_change
    outcomes = race([ @buyer_session, @member_session ]) do |index|
      order, user = index.zero? ? [ first, @buyer ] : [ second, @member ]
      GroupDeliveryWorkflow.respond!(actor: User.find(user.id), proposal: GroupDeliveryProposal.find(proposal.id),
        order_id: order.id, decision: "accepted")
      :accepted
    end
    assert_equal [ :accepted, :accepted ], outcomes
    assert_equal "applied", proposal.reload.status
    assert_equal 2, @delivery.group_delivery_versions.count
    assert_equal 2, OrderEvent.where(order_id: [ first.id, second.id ], action: "group_delivery_changed").count
    assert_equal [ @target_slot.id, @target_slot.id ], [ first.reload.fulfillment_slot_id, second.reload.fulfillment_slot_id ]
    replays = race([ @buyer_session, @buyer_session ]) do
      GroupDeliveryWorkflow.respond!(actor: User.find(@buyer.id), proposal: GroupDeliveryProposal.find(proposal.id),
        order_id: first.id, decision: "accepted")
      :accepted
    end
    assert_equal [ :accepted, :accepted ], replays
    assert_equal 2, @delivery.group_delivery_versions.count
    assert_equal 2, OrderEvent.where(order_id: [ first.id, second.id ], action: "group_delivery_changed").count
  end

  test "submission racing final consent either voids the old cohort or joins the new version" do
    first = submit_group_order(@buyer)
    preview = prepare_group_order(@member)
    proposal = propose_group_change
    outcomes = race([ @buyer_session, @member_session ]) do |index|
      if index.zero?
        GroupDeliveryWorkflow.respond!(actor: User.find(@buyer.id), proposal: GroupDeliveryProposal.find(proposal.id),
          order_id: first.id, decision: "accepted")
      else
        OrderSubmission.call(actor: User.find(@member.id), accepted_token: preview.fetch(:token))
      end
      :ok
    rescue GroupDeliveryWorkflow::Changed, OrderSubmission::Changed, OrderSubmission::Unavailable
      :changed
    end
    assert_includes [ [ :ok, :changed ], [ :changed, :ok ] ], outcomes
    if proposal.reload.status == "applied"
      assert_equal @target_slot.id, first.reload.fulfillment_slot_id
      assert_equal 1, Order.where(group_delivery_id: @delivery.id).count
    else
      assert_equal "voided", proposal.status
      assert_equal @slot.id, first.reload.fulfillment_slot_id
      assert_equal 2, Order.where(group_delivery_id: @delivery.id).count
    end
    assert_equal Order.count, StockReservation.count
  end

  test "cancellation racing consent cannot leave a cancelled order in a partially moved cohort" do
    first = submit_group_order(@buyer)
    second = submit_group_order(@member)
    proposal = propose_group_change
    answer_group_change(proposal, first, @buyer)
    Current.session = @member_session
    request = OrderWorkflow.call(order_id: second.id, actor: @member, action: "request_cancellation",
      idempotency_key: "cancel-request").order_cancellation_request
    race([ @member_session, @seller_session ]) do |index|
      if index.zero?
        GroupDeliveryWorkflow.respond!(actor: User.find(@member.id), proposal: GroupDeliveryProposal.find(proposal.id),
          order_id: second.id, decision: "accepted")
      else
        OrderWorkflow.call(order_id: second.id, actor: User.find(@seller.id), action: "accept_cancellation",
          idempotency_key: "cancel", cancellation_request_id: request.id)
      end
      :ok
    rescue OrderWorkflow::InvalidTransition
      :changed
    end
    assert_equal "cancelled", second.reload.status
    assert_equal "voided", proposal.reload.status
    assert_equal @slot.id, first.reload.fulfillment_slot_id
    assert_equal @slot.id, second.fulfillment_slot_id
    assert_equal "released", second.order_items.sole.stock_reservation.reload.status
    assert_equal 1, @delivery.group_delivery_versions.count
  end

  test "dispatch racing the last consent cannot switch delivery to pickup after dispatch" do
    point = FulfillmentPoint.create!(name: "Delivery source", mode: "delivery", location: "Address")
    source = make_slot(point, 5, 10)
    choose_point(point)
    Current.session = @seller_session
    @delivery = GroupDeliveryWorkflow.create!(actor: @seller, group: @group, weekly_offer_id: @offer.id,
      slot_id: source.id, final_at: source.starts_at.iso8601(6))
    @slot = source
    order = submit_group_order(@buyer)
    seller_order_action(order, "accept")
    seller_order_action(order, "prepare")
    choose_point(@point)
    proposal = propose_group_change
    outcomes = race([ @buyer_session, @seller_session ]) do |index|
      if index.zero?
        GroupDeliveryWorkflow.respond!(actor: User.find(@buyer.id), proposal: GroupDeliveryProposal.find(proposal.id),
          order_id: order.id, decision: "accepted")
      else
        OrderWorkflow.call(order_id: order.id, actor: User.find(@seller.id), action: "dispatch", idempotency_key: "dispatch")
      end
      :ok
    rescue OrderWorkflow::InvalidTransition
      :invalid
    end
    assert_equal [ :invalid, :ok ], outcomes.sort
    if order.reload.status == "in_delivery"
      assert_equal source.id, order.fulfillment_slot_id
      assert_equal "pending", proposal.reload.status
    else
      assert_equal "preparing", order.status
      assert_equal @target_slot.id, order.fulfillment_slot_id
      assert_equal "applied", proposal.reload.status
    end
  end

  private
    def mixed_submission_race(capacity:, stock:)
      @slot = make_slot(@point, 6, capacity)
      Current.session = @seller_session
      @delivery = GroupDeliveryWorkflow.create!(actor: @seller, group: @group, weekly_offer_id: @offer.id,
        slot_id: @slot.id, final_at: @slot.starts_at.iso8601(6))
      if stock < 50
        ProductInventory.adjust!(product: @product, quantity: (stock - 50).to_s, movement_type: "correction",
          reason: "Race stock", actor: @seller)
      end
      group_preview = prepare_group_order(@buyer)
      Current.session = @outsider_session
      individual_cart = Cart.create!(user: @outsider)
      individual_cart.cart_items.create!(product: @product, quantity: 1)
      individual_preview = OrderSubmission.prepare!(actor: @outsider, cart_id: individual_cart.id, slot_id: @slot.id)
      outcomes = race([ @buyer_session, @outsider_session ]) do |index|
        user, preview = index.zero? ? [ @buyer, group_preview ] : [ @outsider, individual_preview ]
        OrderSubmission.call(actor: User.find(user.id), accepted_token: preview.fetch(:token))
        :submitted
      rescue OrderSubmission::Unavailable
        :unavailable
      end
      assert_equal [ :submitted, :unavailable ], outcomes.sort
      order = Order.sole
      assert_includes [ @buyer.id, @outsider.id ], order.user_id
      if order.user_id == @buyer.id
        assert_equal @delivery.id, order.group_delivery_id
      else
        assert_nil order.group_delivery_id
      end
      assert_equal @slot.id, order.fulfillment_slot_id
      assert_equal 1, Order.occupying_slot.where(fulfillment_slot_id: @slot.id).count
      assert_equal 1, StockReservation.count
      assert_equal 1, StockMovement.where(movement_type: "reservation").count
      assert_equal BigDecimal("1"), @product.inventory.reload.reserved_quantity
      assert_equal 1, CartItem.count
    end

    def race(sessions)
      ready, start = Queue.new, Queue.new
      threads = sessions.each_with_index.map do |session, index|
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            Current.session = Session.find(session.id)
            ActsAsTenant.with_tenant(Shop.find(@shop.id)) do
              ready << true
              Timeout.timeout(10) { start.pop }
              yield index
            end
          ensure
            Current.reset
          end
        end
      end
      sessions.size.times { Timeout.timeout(10) { ready.pop } }
      sessions.size.times { start << true }
      threads.map { |thread| Timeout.timeout(30) { thread.value } }
    ensure
      threads&.each do |thread|
        thread.join(30)
        thread.kill if thread.alive?
        thread.join
      end
    end
end
