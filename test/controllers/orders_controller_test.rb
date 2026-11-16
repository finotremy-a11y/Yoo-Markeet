require "test_helper"

class OrdersControllerTest < ActionDispatch::IntegrationTest
  setup do
    @previous_checkout_flag = Rails.configuration.x.order_checkout_enabled
    @seller = users(:one)
    @buyer = users(:two)
    @other = User.create!(email_address: "other-orders@example.com", password: "password", email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @seller.update!(seller: true)
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Ferme")
    other_application = SellerApplication.create!(user: @other, status: "accepted")
    Shop.create!(user: @other, seller_application: other_application, name: "Autre ferme")
    Current.session = @seller.sessions.create!
    ActsAsTenant.with_tenant(@shop) do
      @product = Product.create!(name: "Pommes", unit_code: "piece", minimum_quantity: 1, quantity_step: 1, published: true)
      ProductPricing.replace_rules!(product: @product, actor: @seller, values: { "base" => "2.00" })
      ProductInventory.adjust!(product: @product, quantity: 3, movement_type: "receipt", reason: "Réception", actor: @seller)
      point = FulfillmentPoint.create!(name: "Ferme", mode: "pickup", location: "Cour", fee_cents: 50)
      slot = point.fulfillment_slots.create!(shop: @shop, starts_at: 2.days.from_now,
        ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 2)
      cart = Cart.create!(user: @buyer)
      cart.cart_items.create!(product: @product, quantity: 1)
      Current.session = @buyer.sessions.create!
      preview = OrderSubmission.prepare!(actor: @buyer, cart_id: cart.id, slot_id: slot.id)
      @order = OrderSubmission.call(actor: @buyer, accepted_token: preview.fetch(:token))
      @product.update!(name: "Nom modifié")
    end
    Current.reset
  end

  teardown do
    Rails.configuration.x.order_checkout_enabled = @previous_checkout_flag
    Current.reset
  end

  test "buyer sees their own frozen order and only confirmed details after acceptance" do
    sign_in_as(@buyer)
    get order_path(@order)
    assert_response :success
    assert_select "h3", "Pommes"
    assert_not_includes response.body, "Nom modifié"
    assert_includes response.body, I18n.t("orders.not_confirmed")
    assert_includes response.body, Money.new(250, "EUR").format

    sign_in_as(@seller)
    ActsAsTenant.with_tenant(@shop) do
      summary = @order.summary
      fulfillment = { "point" => summary.fetch("point"), "slot_id" => summary.fetch("slot_id"), "slot" => summary.fetch("slot") }
      OrderWorkflow.call(order_id: @order.id, actor: @seller, action: "accept", idempotency_key: "accept",
        final_fulfillment_at: summary.fetch("slot").fetch("starts_at"), final_fulfillment: fulfillment)
    end

    sign_in_as(@buyer)
    get order_path(@order)
    assert_response :success
    assert_includes response.body, "Remise confirmée"
    assert_not_includes response.body, I18n.t("orders.not_confirmed")
  end

  %w[leave remove].each do |action|
    test "group #{action} immediately revokes group access but preserves the buyer personal order" do
      group = ActsAsTenant.with_tenant(@shop) do
        record = Group.create!(name: "Groupe indépendant")
        record.group_memberships.create!(user: @other, role: "primary", joined_at: Time.current)
        record.group_memberships.create!(user: @buyer, role: "member", joined_at: Time.current)
        record.update!(status: "active")
        record
      end
      before = @order.attributes
      sign_in_as(@buyer)
      get group_path(group)
      assert_response :success
      if action == "leave"
        post leave_group_memberships_path(group)
      else
        sign_in_as(@seller)
        membership = ActsAsTenant.with_tenant(@shop) { group.group_memberships.find_by!(user: @buyer) }
        delete group_membership_path(group, membership), params: { reason: "Départ confirmé" }
        sign_in_as(@buyer)
      end
      get group_path(group)
      assert_response :not_found
      get order_path(@order)
      assert_response :success
      assert_includes response.body, "Pommes"
      assert_equal before, ActsAsTenant.with_tenant(@shop) { @order.reload.attributes }
      sign_in_as(@other)
      get order_path(@order)
      assert_response :not_found
    end
  end

  test "buyer orders and seller orders are strictly scoped to their respective owner" do
    sign_in_as(@buyer)
    get orders_path
    assert_response :success
    assert_select "a[href=?]", order_path(@order)

    sign_in_as(@seller)
    get order_path(@order)
    assert_response :not_found
    get seller_order_path(@order)
    assert_response :success
    assert_includes response.body, @buyer.email_address

    sign_in_as(@other)
    get order_path(@order)
    assert_response :not_found
    get seller_order_path(@order)
    assert_response :not_found
    get seller_orders_path
    assert_response :success
    assert_select "a[href=?]", seller_order_path(@order), count: 0
    assert_not_includes response.body, @buyer.email_address
  end

  test "seller can still read their shop's history after closure" do
    sign_in_as(@seller)
    ActsAsTenant.with_tenant(@shop) do
      OrderWorkflow.call(order_id: @order.id, actor: @seller, action: "refuse",
        reason_code: "unavailable", idempotency_key: "refuse")
    end
    assert_equal :closed, @shop.close!(actor: @seller, password: "password")
    get seller_order_path(@order)
    assert_response :success
    assert_includes response.body, I18n.t("orders.statuses.refused")
  end

  test "seller can read anonymized history without the former buyer or delivery location" do
    sign_in_as(@buyer)
    request = ActsAsTenant.with_tenant(@shop) do
      OrderWorkflow.call(order_id: @order.id, actor: @buyer, action: "request_cancellation",
        idempotency_key: "request").order_cancellation_request
    end
    sign_in_as(@seller)
    event = ActsAsTenant.with_tenant(@shop) do
      OrderWorkflow.call(order_id: @order.id, actor: @seller, action: "accept_cancellation",
        cancellation_request_id: request.id, idempotency_key: "cancel")
    end
    RetentionPurge.new(event.created_at + 60.months).orders(nil)
    get seller_order_path(@order)
    assert_response :success
    assert_includes response.body, I18n.t("orders.statuses.cancelled")
    assert_includes response.body, "Pommes"
    assert_not_includes response.body, @buyer.email_address
    assert_not_includes response.body, "Cour"
    sign_in_as(@buyer)
    get order_path(@order)
    assert_response :not_found
  end

  test "buyer and seller resolve a cancellation once through their own interfaces" do
    Rails.configuration.x.order_checkout_enabled = true
    sign_in_as(@buyer)
    get order_path(@order)
    assert_select "form[action=?]", order_cancellation_request_path(@order)
    post order_cancellation_request_path(@order), params: { idempotency_key: "buyer-request" }
    assert_redirected_to order_path(@order)
    post order_cancellation_request_path(@order), params: { idempotency_key: "buyer-request" }
    assert_redirected_to order_path(@order)
    request = ActsAsTenant.with_tenant(@shop) { @order.order_cancellation_requests.sole }
    assert_equal "pending", request.status
    assert_equal BigDecimal("1"), ActsAsTenant.with_tenant(@shop) { @product.inventory.reload.reserved_quantity }

    sign_in_as(@seller)
    get seller_order_path(@order)
    assert_select "input[name=?][value=?]", "order_event[action]", "accept_cancellation"
    values = { action: "accept_cancellation", cancellation_request_id: request.id, idempotency_key: "seller-decision" }
    post seller_order_events_path(@order), params: { order_event: values }
    assert_redirected_to seller_order_path(@order)
    post seller_order_events_path(@order), params: { order_event: values }
    assert_redirected_to seller_order_path(@order)
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "cancelled", @order.reload.status
      assert_equal "accepted", request.reload.status
      assert_equal BigDecimal("0"), @product.inventory.reload.reserved_quantity
      assert_equal 1, @order.order_events.where(action: "accept_cancellation").count
    end
  end

  test "seller actions validate fulfillment time and payment correction" do
    Rails.configuration.x.order_checkout_enabled = true
    sign_in_as(@seller)
    get seller_order_path(@order)
    assert_select "input[name=?]", "order_event[fulfillment_at]"
    accept = { action: "accept", idempotency_key: "accept", fulfillment_at: "2026-03-29T02:30" }
    post seller_order_events_path(@order), params: { order_event: accept }
    assert_equal I18n.t("orders.workflow.invalid"), flash[:alert]
    assert_equal "submitted", @order.reload.status

    accept[:fulfillment_at] = Time.iso8601(@order.summary.fetch("slot").fetch("starts_at")).in_time_zone("Paris").strftime("%Y-%m-%dT%H:%M:%S.%6N")
    post seller_order_events_path(@order), params: { order_event: accept }
    assert_equal "accepted", @order.reload.status
    assert @order.confirmed_fulfillment_at.present?
    post seller_order_events_path(@order), params: { order_event: { action: "mark_paid", idempotency_key: "paid" } }
    assert_equal "paid", @order.reload.payment_status
    post seller_order_events_path(@order), params: { order_event: { action: "correct_payment", idempotency_key: "correction" } }
    assert_equal I18n.t("orders.workflow.invalid"), flash[:alert]
    assert_equal "paid", @order.reload.payment_status
    post seller_order_events_path(@order), params: { order_event: { action: "correct_payment", idempotency_key: "correction", reason: "Erreur de saisie" } }
    assert_equal "pending", @order.reload.payment_status
  end

  test "workflow actions are disabled by default and isolated between buyers and shops" do
    Rails.configuration.x.order_checkout_enabled = false
    sign_in_as(@buyer)
    post order_cancellation_request_path(@order), params: { idempotency_key: "request" }
    assert_response :not_found
    sign_in_as(@seller)
    post seller_order_events_path(@order), params: { order_event: { action: "refuse", idempotency_key: "refuse", reason_code: "other" } }
    assert_response :not_found

    Rails.configuration.x.order_checkout_enabled = true
    sign_in_as(@other)
    post order_cancellation_request_path(@order), params: { idempotency_key: "request" }
    assert_response :not_found
    post seller_order_events_path(@order), params: { order_event: { action: "refuse", idempotency_key: "refuse", reason_code: "other" } }
    assert_response :not_found
    assert_equal "submitted", @order.reload.status
  end

  test "seller proposes a price and only the buyer can accept the displayed terms" do
    Rails.configuration.x.order_checkout_enabled = true
    item = ActsAsTenant.with_tenant(@shop) { @order.order_items.sole }
    sign_in_as(@seller)
    post seller_order_events_path(@order), params: { order_event: {
      action: "propose_price_change", idempotency_key: "proposal", order_item_id: item.id, new_unit_price: "3,01"
    } }
    assert_redirected_to seller_order_path(@order)
    proposal = ActsAsTenant.with_tenant(@shop) { @order.order_price_proposals.sole }
    assert_equal 250, @order.reload.total_cents
    sign_in_as(@other)
    post order_price_proposal_decision_path(@order, proposal), params: { decision: "accept", idempotency_key: "other" }
    assert_response :not_found

    sign_in_as(@buyer)
    get order_path(@order)
    assert_includes response.body, Money.new(200, "EUR").format
    assert_includes response.body, Money.new(301, "EUR").format
    assert_includes response.body, Money.new(351, "EUR").format
    post order_price_proposal_decision_path(@order, proposal), params: { decision: "accept", idempotency_key: "consent" }
    assert_redirected_to order_path(@order)
    assert_equal 351, @order.reload.total_cents
    assert_equal "accepted", proposal.reload.status
    get order_path(@order)
    assert_includes response.body, I18n.t("orders.events.accept_price_change")
    assert_includes response.body, Money.new(200, "EUR").format
    assert_includes response.body, Money.new(301, "EUR").format
  end

  test "dispatched orders explain the mode restriction to both parties and reject earlier proposals without blocking contact" do
    Rails.configuration.x.order_checkout_enabled = true
    sign_in_as(@seller)
    proposal, pickup = ActsAsTenant.with_tenant(@shop) do
      terms = @order.summary.slice("point", "slot_id", "slot")
      OrderWorkflow.call(order_id: @order.id, actor: @seller, action: "accept", idempotency_key: "accept",
        final_fulfillment_at: terms.dig("slot", "starts_at"), final_fulfillment: terms)
      pickup = @order.fulfillment_slot
      point = FulfillmentPoint.create!(name: "Delivery", mode: "delivery", location: "Delivery address")
      delivery = point.fulfillment_slots.create!(shop: @shop, starts_at: pickup.starts_at,
        ends_at: pickup.ends_at, closes_at: pickup.closes_at, capacity: 2)
      change = OrderWorkflow.call(order_id: @order.id, actor: @seller, action: "propose_fulfillment_change",
        idempotency_key: "delivery", target_slot_id: delivery.id, final_fulfillment_at: delivery.starts_at.iso8601(6),
        reason: "Delivery requested").order_fulfillment_proposal
      sign_in_as(@buyer)
      OrderWorkflow.call(order_id: @order.id, actor: @buyer, action: "accept_fulfillment_change",
        idempotency_key: "delivery-consent", fulfillment_proposal_id: change.id)
      sign_in_as(@seller)
      OrderWorkflow.call(order_id: @order.id, actor: @seller, action: "prepare", idempotency_key: "prepare")
      pending = OrderWorkflow.call(order_id: @order.id, actor: @seller, action: "propose_fulfillment_change",
        idempotency_key: "pickup", target_slot_id: pickup.id, final_fulfillment_at: pickup.starts_at.iso8601(6),
        reason: "Pickup requested").order_fulfillment_proposal
      [ pending, pickup ]
    end
    sign_in_as(@buyer)
    get order_path(@order)
    assert_select "button", text: I18n.t("fulfillment.accept_change"), count: 1
    sign_in_as(@seller)
    post seller_order_events_path(@order), params: { order_event: { action: "dispatch", idempotency_key: "dispatch" } }
    assert_redirected_to seller_order_path(@order)
    message = I18n.t("fulfillment.mode_change_after_dispatch")
    get seller_order_path(@order)
    assert_includes response.body, message
    assert_select "textarea[name=?]", "order_event[reason]", id: "incident_message"
    original = @order.reload.attributes
    inventory = ActsAsTenant.with_tenant(@shop) { @product.inventory.reload.attributes }
    events_count = ActsAsTenant.with_tenant(@shop) { @order.order_events.count }

    sign_in_as(@buyer)
    get order_path(@order)
    assert_includes response.body, message
    assert_select "button", text: I18n.t("fulfillment.accept_change"), count: 0
    assert_select "button", text: I18n.t("fulfillment.deny_change"), count: 1
    2.times do |index|
      post order_fulfillment_proposal_decision_path(@order, proposal),
        params: { decision: "accept", idempotency_key: "stale-#{index}" }
      assert_redirected_to order_path(@order)
      assert_equal message, flash[:alert]
    end
    ActsAsTenant.with_tenant(@shop) do
      assert_equal original, @order.reload.attributes
      assert_equal inventory, @product.inventory.reload.attributes
      assert_equal events_count, @order.order_events.count
      assert_equal "pending", proposal.reload.status
      assert_equal 0, Order.occupying_slot.where(fulfillment_slot_id: pickup.id).count
    end

    sign_in_as(@seller)
    post seller_order_events_path(@order), params: { order_event: {
      action: "withdraw_fulfillment_change", idempotency_key: "withdraw", fulfillment_proposal_id: proposal.id
    } }
    get seller_order_path(@order)
    assert_select "input[name=?][value=?]", "order_event[target_slot_id]", pickup.id, count: 0
    assert_select "input[name=?][value=?]", "order_event[target_slot_id]", @order.fulfillment_slot_id, count: 1
    post seller_order_events_path(@order), params: { order_event: {
      action: "propose_fulfillment_change", idempotency_key: "new-pickup", target_slot_id: pickup.id,
      fulfillment_at: pickup.starts_at.in_time_zone("Paris").strftime("%Y-%m-%dT%H:%M:%S.%6N"), reason: "Pickup requested"
    } }
    assert_equal message, flash[:alert]
    post seller_order_events_path(@order), params: { order_event: {
      action: "report_fulfillment_incident", idempotency_key: "contact", reason: "Contact individuel après expédition"
    } }
    assert_redirected_to seller_order_path(@order)
    ActsAsTenant.with_tenant(@shop) do
      event = @order.order_events.find_by!(action: "report_fulfillment_incident")
      OrderNotificationRecorder.call(event: event)
      notification = OrderNotification.find_by!(order_event: event)
      assert_equal @buyer.id, notification.recipient_id
      assert_includes notification.message, "Contact individuel après expédition"
    end
    sign_in_as(@buyer)
    get order_path(@order)
    assert_includes response.body, "Contact individuel après expédition"
    assert_equal original, @order.reload.attributes
  end

  test "a delivered order directs returns outside the platform and no longer offers cancellation" do
    Rails.configuration.x.order_checkout_enabled = true
    sign_in_as(@seller)
    ActsAsTenant.with_tenant(@shop) do
      terms = @order.summary.slice("point", "slot_id", "slot")
      OrderWorkflow.call(order_id: @order.id, actor: @seller, action: "accept", idempotency_key: "accept",
        final_fulfillment_at: terms.fetch("slot").fetch("starts_at"), final_fulfillment: terms)
      %w[prepare mark_ready deliver].each do |action|
        OrderWorkflow.call(order_id: @order.id, actor: @seller, action: action, idempotency_key: action)
      end
    end
    sign_in_as(@buyer)
    get order_path(@order)
    assert_response :success
    assert_includes response.body, I18n.t("orders.return_notice")
    assert_select "form[action=?]", order_cancellation_request_path(@order), count: 0
  end

      test "fulfillment proposals require buyer consent and endpoints preserve access and feature gates" do
        Rails.configuration.x.order_checkout_enabled = true
        sign_in_as(@seller)
        target = ActsAsTenant.with_tenant(@shop) do
          terms = @order.summary.slice("point", "slot_id", "slot")
          OrderWorkflow.call(order_id: @order.id, actor: @seller, action: "accept", idempotency_key: "accept",
            final_fulfillment_at: terms.dig("slot", "starts_at"), final_fulfillment: terms)
          point = FulfillmentPoint.create!(name: "Replacement", location: "Replacement address", mode: "pickup",
            fee_cents: 500, instructions: "Use the gate")
          start = 3.days.from_now.change(sec: 0, usec: 0)
          point.fulfillment_slots.create!(shop: @shop, starts_at: start, ends_at: start + 1.hour,
            closes_at: 1.day.from_now, capacity: 1)
        end
        post seller_order_events_path(@order), params: { order_event: {
          action: "propose_fulfillment_change", idempotency_key: "proposal", reason: "Road closed",
          target_slot_id: target.id, fulfillment_at: target.starts_at.in_time_zone("Paris").strftime("%Y-%m-%dT%H:%M")
        } }
        assert_redirected_to seller_order_path(@order)
        proposal = ActsAsTenant.with_tenant(@shop) { @order.order_fulfillment_proposals.sole }
        original_slot_id = @order.fulfillment_slot_id
        sign_in_as(@other)
        post order_fulfillment_proposal_decision_path(@order, proposal), params: { decision: "accept", idempotency_key: "other" }
        assert_response :not_found

        sign_in_as(@buyer)
        get order_path(@order)
        assert_select "form[action=?]", order_fulfillment_proposal_decision_path(@order, proposal), count: 2
        assert_includes response.body, "Use the gate"
        assert_equal original_slot_id, @order.reload.fulfillment_slot_id
        Rails.configuration.x.order_checkout_enabled = false
        post order_fulfillment_proposal_decision_path(@order, proposal), params: { decision: "accept", idempotency_key: "disabled" }
        assert_response :not_found
        assert_equal original_slot_id, @order.reload.fulfillment_slot_id
        Rails.configuration.x.order_checkout_enabled = true
        post order_fulfillment_proposal_decision_path(@order, proposal), params: { decision: "invalid", idempotency_key: "invalid" }
        assert_equal I18n.t("orders.workflow.invalid"), flash[:alert]
        post order_fulfillment_proposal_decision_path(@order, proposal), params: { decision: "accept", idempotency_key: "consent" }
        assert_redirected_to order_path(@order)
        assert_equal target.id, @order.reload.fulfillment_slot_id
        assert_equal 250, @order.total_cents
        assert_equal 50, @order.fee_cents
      end
end
