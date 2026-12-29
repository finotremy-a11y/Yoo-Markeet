require "test_helper"

class SellerOrderDeliveryPaymentAccessTest < ActionDispatch::IntegrationTest
  setup do
    @previous_checkout_enabled = Rails.configuration.x.order_checkout_enabled
    Rails.configuration.x.order_checkout_enabled = true
    @owner = verified_user("order-access-owner@example.com")
    @shop = create_shop(@owner, "Ferme commandes")
    @buyer = verified_user("order-access-buyer@example.com")
    @delivery_buyer = verified_user("order-access-delivery-buyer@example.com")
    @staff = verified_user("order-access-staff@example.com")
    @other_owner = verified_user("order-access-other-owner@example.com")
    @other_shop = create_shop(@other_owner, "Autre ferme")
    @other_buyer = verified_user("order-access-other-buyer@example.com")

    Current.session = @owner.sessions.create!
    @product, @pickup_slot, @delivery_slot = ActsAsTenant.with_tenant(@shop) do
      product = Product.create!(name: "Pommes", unit_code: "piece", minimum_quantity: 1, quantity_step: 1, published: true)
      ProductPricing.replace_rules!(product:, actor: @owner, values: { "base" => "2.00" })
      ProductInventory.adjust!(product:, quantity: 20, movement_type: "receipt", reason: "Réception", actor: @owner)
      pickup = create_slot(mode: "pickup", name: "Retrait")
      delivery = create_slot(mode: "delivery", name: "Tournée")
      [ product, pickup, delivery ]
    end
    @order = submit_order(@shop, @buyer, @product, @pickup_slot)
    @delivery_order = submit_order(@shop, @delivery_buyer, @product, @delivery_slot)
    @other_order = create_other_order
    prepare_delivery_order
    Current.reset
  end

  teardown do
    Rails.configuration.x.order_checkout_enabled = @previous_checkout_enabled
    Current.reset
  end

  test "orders permission alone reads and accepts orders but cannot change delivery or payment" do
    add_staff(@staff, %w[orders])
    Current.session = @staff.sessions.create!
    ActsAsTenant.with_tenant(@shop) do
      assert_raises(Pundit::NotAuthorizedError) do
        OrderWorkflow.call(order_id: @order.id, actor: @staff, action: "mark_paid", idempotency_key: "direct-paid")
      end
    end
    Current.reset
    sign_in_as(@staff)

    get seller_orders_path
    assert_response :success
    assert_includes response.body, seller_order_path(@order)
    assert_not_includes response.body, seller_order_path(@other_order)
    get seller_order_path(@order)
    assert_response :success
    assert_not_includes response.body, I18n.t("orders.payment")
    assert_select "button", text: I18n.t("orders.workflow.mark_paid"), count: 0

    summary = @order.summary
    post seller_order_events_path(@order), params: { order_event: {
      action: "accept", idempotency_key: "orders-staff-accept",
      fulfillment_at: Time.iso8601(summary.fetch("slot").fetch("starts_at")).in_time_zone("Paris")
        .strftime("%Y-%m-%dT%H:%M:%S.%6N")
    } }
    assert_redirected_to seller_order_path(@order)
    assert_equal "accepted", @order.reload.status

    post seller_order_events_path(@delivery_order), params: { order_event: { action: "dispatch", idempotency_key: "orders-staff-dispatch" } }
    assert_response :not_found
    post seller_order_events_path(@order), params: { order_event: { action: "mark_paid", idempotency_key: "orders-staff-paid" } }
    assert_response :not_found
    assert_equal "pending", @order.reload.payment_status
  end

  test "deliveries permission alone manages delivery actions but not orders or payments" do
    add_staff(@staff, %w[deliveries])
    sign_in_as(@staff)

    get seller_fulfillment_points_path
    assert_response :success
    get seller_orders_path
    assert_response :not_found

    post seller_order_events_path(@delivery_order), params: { order_event: { action: "dispatch", idempotency_key: "delivery-staff-dispatch" } }
    assert_redirected_to seller_order_path(@delivery_order)
    assert_equal "in_delivery", @delivery_order.reload.status
    post seller_order_events_path(@delivery_order), params: { order_event: { action: "deliver", idempotency_key: "delivery-staff-deliver" } }
    assert_redirected_to seller_order_path(@delivery_order)
    assert_equal "delivered", @delivery_order.reload.status

    note = ActsAsTenant.with_tenant(@shop) do
      event = @delivery_order.order_events.find_by!(action: "deliver")
      items = @delivery_order.order_items.order(:id).map do |item|
        item.attributes.slice("product_name", "unit_code", "unit_price_cents", "line_total_cents")
          .merge("quantity" => item.quantity.to_s("F"))
      end
      DeliveryNote.create!(shop: @shop, order: @delivery_order, order_event: event,
        delivered_at: event.created_at, snapshot: { "items" => items, "fee_cents" => @delivery_order.fee_cents,
          "total_cents" => @delivery_order.total_cents })
    end
    get delivery_note_path(note)
    assert_response :success
    assert_includes response.body, "Pommes"
    assert_select "a[href=?]", seller_order_path(@delivery_order), count: 0
    assert_select "a[href=?]", order_path(@delivery_order), count: 0

    post seller_order_events_path(@order), params: { order_event: { action: "accept", idempotency_key: "delivery-staff-accept" } }
    assert_response :not_found
    post seller_order_events_path(@order), params: { order_event: { action: "mark_paid", idempotency_key: "delivery-staff-paid" } }
    assert_response :not_found
    assert_equal "submitted", @order.reload.status
    assert_equal "pending", @order.reload.payment_status
  end

  test "payments permission alone marks and corrects status with an immutable audit" do
    add_staff(@staff, %w[payments])
    Current.session = @staff.sessions.create!
    ActsAsTenant.with_tenant(@shop) do
      assert_raises(Pundit::NotAuthorizedError) do
        summary = @order.summary
        fulfillment = { "point" => summary.fetch("point"), "slot_id" => summary.fetch("slot_id"), "slot" => summary.fetch("slot") }
        OrderWorkflow.call(order_id: @order.id, actor: @staff, action: "accept", idempotency_key: "direct-accept",
          final_fulfillment: fulfillment, final_fulfillment_at: summary.fetch("slot").fetch("starts_at"))
      end
    end
    Current.reset
    sign_in_as(@staff)

    get seller_orders_path
    assert_response :not_found
    get seller_order_path(@order)
    assert_response :not_found
    post seller_order_events_path(@order), params: { order_event: { action: "accept", idempotency_key: "payment-staff-accept" } }
    assert_response :not_found

    post seller_order_events_path(@order), params: { order_event: { action: "mark_paid", idempotency_key: "payment-staff-paid" } }
    assert_redirected_to seller_order_path(@order)
    assert_equal "paid", @order.reload.payment_status
    payment_record = ActsAsTenant.with_tenant(@shop) { OrderPaymentRecord.where(order: @order).sole }
    assert_equal [ @staff.id, "pending", "paid", nil ],
      payment_record.attributes.values_at("actor_id", "from_payment_status", "to_payment_status", "reason")

    post seller_order_events_path(@order), params: { order_event: { action: "correct_payment", idempotency_key: "payment-staff-correction" } }
    assert_redirected_to seller_order_path(@order)
    assert_equal "paid", @order.reload.payment_status
    post seller_order_events_path(@order), params: { order_event: {
      action: "correct_payment", idempotency_key: "payment-staff-correction", reason: "Erreur de saisie"
    } }
    assert_redirected_to seller_order_path(@order)
    assert_equal "pending", @order.reload.payment_status
    correction = ActsAsTenant.with_tenant(@shop) { OrderPaymentRecord.where(order: @order).order(:id).last }
    assert_equal [ @staff.id, "paid", "pending", "Erreur de saisie" ],
      correction.attributes.values_at("actor_id", "from_payment_status", "to_payment_status", "reason")
    assert_raises(ActiveRecord::RecordNotSaved) { correction.update!(reason: "Modification") }
  end

  test "an unrelated permission and unmapped actions fail closed without writes" do
    add_staff(@staff, %w[catalog])
    sign_in_as(@staff)

    [ "refuse", "mark_paid", "report_fulfillment_incident", "unknown" ].each do |action|
      post seller_order_events_path(@order), params: { order_event: { action:, idempotency_key: SecureRandom.uuid } }
      assert_response :not_found, action
    end
    assert_equal "submitted", @order.reload.status
    assert_equal "pending", @order.reload.payment_status
    assert_empty ActsAsTenant.with_tenant(@shop) { @order.order_events.where.not(action: "submit") }
  end

  test "a right revoked after the form was opened is rejected before the event is written" do
    membership = add_staff(@staff, %w[orders payments])
    sign_in_as(@staff)
    get seller_order_path(@order)
    assert_response :success

    with_session(@owner) do
      ShopStaffWorkflow.new(actor: @owner, shop: @shop).update_permissions!(membership.id, %w[orders])
    end
    post seller_order_events_path(@order), params: { order_event: { action: "mark_paid", idempotency_key: "revoked-payment" } }
    assert_response :not_found
    assert_equal "pending", @order.reload.payment_status

    with_session(@owner) do
      ShopStaffWorkflow.new(actor: @owner, shop: @shop).revoke!(membership.id)
    end
    post seller_order_events_path(@order), params: { order_event: {
      action: "accept", idempotency_key: "revoked-orders", fulfillment_at: @order.summary.fetch("slot").fetch("starts_at")
    } }
    assert_redirected_to shop_selection_path
    assert_equal "submitted", @order.reload.status
    assert_empty ActsAsTenant.with_tenant(@shop) { @order.order_events.where.not(action: "submit") }
  end

  test "manual payment cannot target another shop or be corrected after payment permission is withdrawn" do
    membership = add_staff(@staff, %w[orders payments])
    sign_in_as(@staff)
    get seller_order_path(@order)
    assert_response :success

    assert_no_changes -> { order_payment_snapshot(@other_shop, @other_order) } do
      assert_no_enqueued_jobs do
        post seller_order_events_path(@other_order), params: { order_event: { action: "mark_paid", idempotency_key: "other-shop-payment" } }
        assert_response :not_found
      end
    end

    post seller_order_events_path(@order), params: { order_event: { action: "mark_paid", idempotency_key: "payment-before-withdrawal" } }
    assert_redirected_to seller_order_path(@order)
    assert_equal "paid", @order.reload.payment_status
    assert_equal 1, ActsAsTenant.with_tenant(@shop) { OrderPaymentRecord.where(order: @order).count }

    with_session(@owner) do
      ShopStaffWorkflow.new(actor: @owner, shop: @shop).update_permissions!(membership.id, %w[orders])
    end
    assert_no_changes -> { order_payment_snapshot(@shop, @order) } do
      assert_no_business_writes do
        post seller_order_events_path(@order), params: { order_event: {
          action: "correct_payment", idempotency_key: "correction-after-withdrawal", reason: "Erreur de saisie"
        } }
        assert_response :not_found
      end
    end
  end

  test "withdrawing orders permission rejects acceptance while payments permission remains" do
    membership = add_staff(@staff, %w[orders payments])
    sign_in_as(@staff)
    get seller_order_path(@order)
    assert_response :success

    with_session(@owner) do
      ShopStaffWorkflow.new(actor: @owner, shop: @shop).update_permissions!(membership.id, %w[payments])
    end
    assert_no_changes -> { order_payment_snapshot(@shop, @order) } do
      assert_no_business_writes do
        post seller_order_events_path(@order), params: { order_event: {
          action: "accept", idempotency_key: "accept-after-withdrawal",
          fulfillment_at: @order.summary.fetch("slot").fetch("starts_at")
        } }
        assert_response :not_found
      end
    end
    get seller_order_path(@order)
    assert_response :not_found
    post seller_order_events_path(@order), params: { order_event: { action: "mark_paid", idempotency_key: "payment-still-allowed" } }
    assert_redirected_to seller_order_path(@order)
    assert_equal "paid", @order.reload.payment_status
  end

  test "seller owner keeps all order, delivery and payment actions" do
    sign_in_as(@owner)
    get seller_order_path(@order)
    assert_response :success
    assert_includes response.body, I18n.t("orders.payment")
    assert_select "button", text: I18n.t("orders.workflow.mark_paid"), count: 1

    post seller_order_events_path(@order), params: { order_event: { action: "mark_paid", idempotency_key: "owner-paid" } }
    assert_redirected_to seller_order_path(@order)
    assert_equal "paid", @order.reload.payment_status
  end

  test "access stays within the staff shop even when the member owns another shop" do
    membership = add_staff(@staff, %w[orders payments])
    own_shop = create_shop(@staff, "Boutique propre du collaborateur")
    assert membership
    sign_in_as(@staff)
    patch shop_selection_path, params: { shop_selection: { shop_id: own_shop.id, version: 0 } }
    assert_response :see_other

    get seller_orders_path
    assert_response :success
    assert_not_includes response.body, seller_order_path(@order)
    get seller_order_path(@order)
    assert_response :not_found
    post seller_order_events_path(@order), params: { shop_context_version: "2",
      order_event: { action: "mark_paid", idempotency_key: "other-shop" } }
    assert_response :not_found
    assert_equal "pending", @order.reload.payment_status
    assert_equal own_shop.id, Shop.find_by!(user_id: @staff.id).id
  end

  test "orders staff can prepare and resolve cancellations while unrelated staff cannot" do
    add_staff(@staff, %w[orders])
    unrelated = verified_user("order-access-unrelated@example.com")
    add_staff(unrelated, %w[catalog])
    fulfillment_at = Time.iso8601(@order.summary.fetch("slot").fetch("starts_at")).in_time_zone("Paris")
      .strftime("%Y-%m-%dT%H:%M:%S.%6N")

    accept = { action: "accept", idempotency_key: "orders-accept", fulfillment_at: }
    assert_order_action_denied(unrelated, @order, accept)
    sign_in_as(@staff)
    post seller_order_events_path(@order), params: { order_event: accept }
    assert_redirected_to seller_order_path(@order)
    assert_equal "accepted", @order.reload.status

    sign_in_as(@buyer)
    post order_cancellation_request_path(@order), params: { idempotency_key: "cancel-first" }
    assert_redirected_to order_path(@order)
    cancellation = ActsAsTenant.with_tenant(@shop) { @order.order_cancellation_requests.sole }
    deny = { action: "deny_cancellation", idempotency_key: "orders-deny", cancellation_request_id: cancellation.id,
      reason: "Commande déjà préparée" }
    assert_order_action_denied(unrelated, @order, deny)
    sign_in_as(@staff)
    post seller_order_events_path(@order), params: { order_event: deny }
    assert_redirected_to seller_order_path(@order)
    assert_equal "denied", cancellation.reload.status

    sign_in_as(@buyer)
    post order_cancellation_request_path(@order), params: { idempotency_key: "cancel-second" }
    assert_redirected_to order_path(@order)
    cancellation = ActsAsTenant.with_tenant(@shop) { @order.order_cancellation_requests.order(:id).last }

    %w[prepare mark_ready].each do |action|
      values = { action:, idempotency_key: "orders-#{action}" }
      assert_order_action_denied(unrelated, @order, values)
      sign_in_as(@staff)
      post seller_order_events_path(@order), params: { order_event: values }
      assert_redirected_to seller_order_path(@order)
      assert_equal action == "prepare" ? "preparing" : "ready", @order.reload.status
    end
    cancel = { action: "accept_cancellation", idempotency_key: "orders-cancel", cancellation_request_id: cancellation.id }
    assert_order_action_denied(unrelated, @order, cancel)
    sign_in_as(@staff)
    post seller_order_events_path(@order), params: { order_event: cancel }
    assert_redirected_to seller_order_path(@order)
    assert_equal "accepted", cancellation.reload.status
    assert_equal "cancelled", @order.reload.status
    ActsAsTenant.with_tenant(@shop) do
      events = @order.order_events.where(action: %w[accept deny_cancellation prepare mark_ready accept_cancellation]).order(:id)
      assert_equal %w[accept deny_cancellation prepare mark_ready accept_cancellation], events.pluck(:action)
      assert_equal [ @staff.id ], events.reorder(nil).distinct.pluck(:actor_id)
    end
  end

  test "orders staff can propose prices and refuse while unrelated staff cannot" do
    buyer = verified_user("order-access-refusal-buyer@example.com")
    refusal_order = submit_order(@shop, buyer, @product, @pickup_slot)
    add_staff(@staff, %w[orders])
    unrelated = verified_user("order-access-unrelated@example.com")
    add_staff(unrelated, %w[catalog])
    item = ActsAsTenant.with_tenant(@shop) { @order.order_items.sole }
    proposal = { action: "propose_price_change", idempotency_key: "orders-proposal",
      order_item_id: item.id, new_unit_price: "3,01" }
    assert_order_action_denied(unrelated, @order, proposal)
    sign_in_as(@staff)
    post seller_order_events_path(@order), params: { order_event: proposal }
    assert_redirected_to seller_order_path(@order)
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "pending", @order.order_price_proposals.sole.status
      assert_equal @staff.id, @order.order_events.find_by!(action: "propose_price_change").actor_id
    end

    refusal = { action: "refuse", idempotency_key: "orders-refuse", reason_code: "unavailable" }
    assert_order_action_denied(unrelated, refusal_order, refusal)
    sign_in_as(@staff)
    post seller_order_events_path(refusal_order), params: { order_event: refusal }
    assert_redirected_to seller_order_path(refusal_order)
    assert_equal "refused", refusal_order.reload.status
    ActsAsTenant.with_tenant(@shop) do
      assert_equal @staff.id, refusal_order.order_events.find_by!(action: "refuse").actor_id
    end
  end

  test "owner sees fulfillment actions only for the appropriate order state" do
    sign_in_as(@owner)
    get seller_order_path(@delivery_order)
    assert_response :success
    assert_select 'input[name="order_event[action]"][value="propose_fulfillment_change"]'
    assert_select 'input[name="order_event[target_slot_id]"][value=?]', @pickup_slot.id.to_s
    assert_select 'input[name="order_event[action]"][value="withdraw_fulfillment_change"]', count: 0

    proposal = ActsAsTenant.with_tenant(@shop) do
      OrderWorkflow.call(
        order_id: @delivery_order.id, actor: @owner, action: "propose_fulfillment_change",
        idempotency_key: SecureRandom.uuid, target_slot_id: @pickup_slot.id,
        final_fulfillment_at: @pickup_slot.starts_at.iso8601(6), reason: "Synthetic change"
      ).order_fulfillment_proposal
    end
    get seller_order_path(@delivery_order)
    assert_response :success
    assert_select 'input[name="order_event[action]"][value="propose_fulfillment_change"]', count: 0
    assert_select 'input[name="order_event[action]"][value="withdraw_fulfillment_change"]', count: 1

    ActsAsTenant.with_tenant(@shop) do
      OrderWorkflow.call(
        order_id: @delivery_order.id, actor: @owner, action: "withdraw_fulfillment_change",
        idempotency_key: SecureRandom.uuid, fulfillment_proposal_id: proposal.id
      )
      OrderWorkflow.call(order_id: @delivery_order.id, actor: @owner, action: "dispatch", idempotency_key: SecureRandom.uuid)
      OrderWorkflow.call(order_id: @delivery_order.id, actor: @owner, action: "deliver", idempotency_key: SecureRandom.uuid)
    end
    get seller_order_path(@delivery_order)
    assert_response :success
    assert_select "h2", text: I18n.t("fulfillment.manage"), count: 0
  end

  test "staff never see fulfillment actions before or after permission revocation" do
    membership = add_staff(@staff, %w[orders deliveries])
    sign_in_as(@staff)
    get seller_order_path(@delivery_order)
    assert_response :success
    assert_select "h2", text: I18n.t("fulfillment.manage"), count: 0
    assert_select 'input[name="order_event[action]"][value="propose_fulfillment_change"]', count: 0

    proposal = with_session(@owner) do
      pending_proposal = nil
      ActsAsTenant.with_tenant(@shop) do
        pending_proposal = OrderWorkflow.call(
          order_id: @delivery_order.id, actor: @owner, action: "propose_fulfillment_change",
          idempotency_key: SecureRandom.uuid, target_slot_id: @pickup_slot.id,
          final_fulfillment_at: @pickup_slot.starts_at.iso8601(6), reason: "Synthetic change"
        ).order_fulfillment_proposal
      end
      ShopStaffWorkflow.new(actor: @owner, shop: @shop).update_permissions!(membership.id, %w[orders])
      pending_proposal
    end
    get seller_order_path(@delivery_order)
    assert_response :success
    assert_select "h2", text: I18n.t("fulfillment.manage"), count: 0
    assert_select 'input[name="order_event[action]"][value="withdraw_fulfillment_change"]', count: 0
    assert_no_business_writes do
      post seller_order_events_path(@delivery_order), params: {
        order_event: {
          action: "withdraw_fulfillment_change", idempotency_key: SecureRandom.uuid,
          fulfillment_proposal_id: proposal.id
        }
      }
      assert_response :not_found
    end
  end

  private
    def order_payment_snapshot(shop, order)
      ActsAsTenant.with_tenant(shop) do
        [ order.reload.attributes, order.order_events.order(:id).map(&:attributes),
          OrderPaymentRecord.where(order:).order(:id).map(&:attributes) ]
      end
    end

    def assert_order_action_denied(user, order, values)
      sign_in_as(user)
      original_order = order.reload.attributes
      assert_no_business_writes(values[:action]) do
        post seller_order_events_path(order), params: { order_event: values }
        assert_response :not_found, values[:action]
      end
      assert_equal original_order, order.reload.attributes
    end

    def assert_no_business_writes(message = nil)
      writes = []
      callback = lambda do |*, payload|
        sql = payload[:sql]
        writes << sql if sql.match?(/\A\s*(INSERT|UPDATE|DELETE)\b/i) &&
          !sql.match?(/\A\s*(INSERT INTO|UPDATE|DELETE FROM)\s+"sessions"/i)
      end
      assert_no_enqueued_jobs do
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
      end
      assert_empty writes, message
    end

    def create_shop(user, name)
      application = SellerApplication.create!(user:, status: "accepted")
      user.update!(seller: true)
      Shop.create!(user:, seller_application: application, name:)
    end

    def create_slot(mode:, name:)
      point = FulfillmentPoint.create!(name:, mode:, location: "Adresse test", fee_cents: 0)
      point.fulfillment_slots.create!(shop: @shop, starts_at: 3.days.from_now.beginning_of_hour,
        ends_at: 3.days.from_now.beginning_of_hour + 1.hour, closes_at: 2.days.from_now, capacity: 10)
    end

    def submit_order(shop, buyer, product, slot)
      Current.session = buyer.sessions.create!
      ActsAsTenant.with_tenant(shop) do
        cart = Cart.create!(user: buyer)
        cart.cart_items.create!(product:, quantity: 1)
        preview = OrderSubmission.prepare!(actor: buyer, cart_id: cart.id, slot_id: slot.id)
        OrderSubmission.call(actor: buyer, accepted_token: preview.fetch(:token))
      end
    end

    def create_other_order
      Current.session = @other_owner.sessions.create!
      product, slot = ActsAsTenant.with_tenant(@other_shop) do
        product = Product.create!(name: "Miel", unit_code: "piece", minimum_quantity: 1, quantity_step: 1, published: true)
        ProductPricing.replace_rules!(product:, actor: @other_owner, values: { "base" => "3.00" })
        ProductInventory.adjust!(product:, quantity: 10, movement_type: "receipt", reason: "Réception", actor: @other_owner)
        [ product, create_other_slot ]
      end
      submit_order(@other_shop, @other_buyer, product, slot)
    end

    def create_other_slot
      point = FulfillmentPoint.create!(name: "Autre point", mode: "pickup", location: "Autre adresse")
      point.fulfillment_slots.create!(shop: @other_shop, starts_at: 3.days.from_now.beginning_of_hour,
        ends_at: 3.days.from_now.beginning_of_hour + 1.hour, closes_at: 2.days.from_now, capacity: 10)
    end

    def prepare_delivery_order
      Current.session = @owner.sessions.create!
      ActsAsTenant.with_tenant(@shop) do
        summary = @delivery_order.summary
        fulfillment = { "point" => summary.fetch("point"), "slot_id" => summary.fetch("slot_id"), "slot" => summary.fetch("slot") }
        OrderWorkflow.call(order_id: @delivery_order.id, actor: @owner, action: "accept",
          idempotency_key: "owner-accept-delivery", final_fulfillment: fulfillment,
          final_fulfillment_at: summary.fetch("slot").fetch("starts_at"))
        OrderWorkflow.call(order_id: @delivery_order.id, actor: @owner, action: "prepare", idempotency_key: "owner-prepare-delivery")
      end
    end

    def verified_user(email)
      User.create!(email_address: email, password: "password-long-enough", email_verified_at: Time.current)
    end

    def with_session(user)
      previous = Current.session
      Current.session = user.sessions.create!
      yield
    ensure
      Current.session = previous
    end

    def add_staff(user, permissions)
      invitation = with_session(@owner) do
        ShopStaffWorkflow.new(actor: @owner, shop: @shop).invite!(email: user.email_address, permissions:)
      end
      token = ActionMailer::Base.deliveries.last.body.to_s[/token=([\w-]+)/, 1]
      assert invitation && token
      with_session(user) { ShopStaffWorkflow.accept!(actor: user, token:) }
      ActsAsTenant.without_tenant { ShopStaffMembership.find_by!(shop: @shop, user:) }
    end
end
