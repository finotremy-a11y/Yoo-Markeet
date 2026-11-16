require "test_helper"

class OrderRetentionTest < ActiveJob::TestCase
  include ActionMailer::TestHelper

  setup do
    @seller = users(:one)
    @seller.update!(seller: true)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Retention shop")
    @buyer = User.create!(email_address: "retention-buyer@example.com", password: "password", email_verified_at: Time.current)
    @seller_session = @seller.sessions.create!
    @buyer_session = @buyer.sessions.create!
    Current.session = @seller_session
    ActsAsTenant.with_tenant(@shop) do
      @product = Product.create!(name: "Product", unit_code: "piece", minimum_quantity: 1, quantity_step: 1, published: true)
      ProductPricing.replace_rules!(product: @product, actor: @seller, values: { "base" => "2.00" })
      ProductInventory.adjust!(product: @product, quantity: 20, movement_type: "receipt", reason: "Receipt", actor: @seller)
      point = FulfillmentPoint.create!(name: "Private point", mode: "pickup", location: "Private address")
      @slot = point.fulfillment_slots.create!(shop: @shop, starts_at: 2.days.from_now,
        ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 10)
      @cart = Cart.create!(user: @buyer)
    end
  end

  teardown { Current.reset }

  test "delivery is anonymized exactly five years later while payment records survive ten years" do
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      paid = seller_action(order, "mark_paid")
      correction = seller_action(order, "correct_payment", reason: "Private correction for buyer")
      Current.session = @buyer_session
      request = OrderWorkflow.call(order_id: order.id, actor: @buyer, action: "request_cancellation",
        idempotency_key: "request").order_cancellation_request
      seller_action(order, "deny_cancellation", cancellation_request_id: request.id, reason: "Private denial")
      seller_action(order, "accept")
      seller_action(order, "prepare")
      seller_action(order, "mark_ready")
      delivered = seller_action(order, "deliver")
      OrderNotificationDispatchJob.perform_now
      notifications = OrderNotification.where(order_id: order.id).pluck(:id)
      before_stock = @product.inventory.reload.attributes.slice("on_hand_quantity", "reserved_quantity", "allocated_quantity")
      deadline = delivered.created_at + 60.months

      assert_equal [ 0, 0 ], RetentionPurge.new(deadline - Rational(1, 1_000_000)).orders(nil)
      assert_equal @buyer.id, order.reload.user_id
      assert_equal [ 1, 0 ], RetentionPurge.new(deadline).orders(nil)
      order.reload
      assert_equal deadline, order.anonymized_at
      assert_nil order.user_id
      assert_nil order.fulfillment_slot_id
      assert_nil order.submission_key
      assert_nil order.summary_digest
      assert_equal({ "mode" => "pickup", "name" => nil, "location" => nil }, order.summary.fetch("point"))
      assert_equal({ "mode" => "pickup", "name" => nil, "location" => nil }, order.confirmed_fulfillment.fetch("point"))
      assert_not order.summary.key?("user_id")
      assert_not order.summary.key?("cart_id")
      assert_not order.confirmed_fulfillment.key?("slot_id")
      assert_equal "delivered", order.status
      assert_equal 200, order.total_cents
      assert_equal 1, @slot.reload.anonymized_occupancy_count
      assert_equal before_stock, @product.inventory.reload.attributes.slice(*before_stock.keys)
      assert_nil request.reload.requested_by_id
      assert_equal "denied", request.status
      assert order.order_events.all? { |event| event.actor_id.nil? && event.session_id.nil? && event.reason.nil? && event.idempotency_key.nil? }
      assert_equal %w[submit mark_paid correct_payment request_cancellation deny_cancellation accept prepare mark_ready deliver],
        order.order_events.order(:id).pluck(:action)
      assert_equal "paid", correction.reload.operation.fetch("from_payment_status")
      assert_equal "pending", correction.operation.fetch("to_payment_status")
      assert_nil order.order_items.sole.stock_reservation.reload.actor_id
      assert StockMovement.where(stock_reservation_id: order.order_items.sole.stock_reservation_id).all? { |movement| movement.actor_id.nil? }
      assert OrderNotification.where(id: notifications).all? { |notification| notification.recipient_id.nil? && notification.email_suppressed_at }
      assert_empty OrderNotificationPolicy::Scope.new(@buyer, OrderNotification).resolve
      assert_no_emails do
        OrderNotificationEmailJob.perform_now(@shop.id, notifications.first)
        OrderNotificationDispatchJob.perform_now(at: deadline)
      end
      assert_equal notifications.size, OrderNotification.where(order_id: order.id).count
      assert_equal [ 0, 0 ], RetentionPurge.new(deadline).orders(nil)
      Current.session = @seller_session
      assert_raises(Pundit::NotAuthorizedError) { seller_action(order, "mark_paid") }

      accounting = OrderPaymentRecord.find_by!(order_event_id: correction.id)
      assert_equal "Private correction for buyer", accounting.reason
      assert_equal @seller.id, accounting.actor_id
      assert_equal @seller_session.id, accounting.session_id
      assert_equal "paid", accounting.from_payment_status
      paid_deadline = paid.created_at + 120.months
      assert_equal [ 0, 0 ], RetentionPurge.new(paid_deadline - Rational(1, 1_000_000)).order_payment_records(nil)
      assert_equal [ 1, 0 ], RetentionPurge.new(paid_deadline).order_payment_records(nil)
      assert_not OrderPaymentRecord.exists?(order_event_id: paid.id)
      assert OrderPaymentRecord.exists?(accounting.id)
      assert_equal [ 1, 0 ], RetentionPurge.new(correction.created_at + 120.months).order_payment_records(nil)
      assert_not OrderPaymentRecord.exists?(accounting.id)
      assert OrderEvent.exists?(correction.id)
    end
  end

  test "cancellation is eligible but unfinished orders are retained" do
    ActsAsTenant.with_tenant(@shop) do
      cancelled = create_order
      Current.session = @buyer_session
      request = OrderWorkflow.call(order_id: cancelled.id, actor: @buyer, action: "request_cancellation",
        idempotency_key: "request").order_cancellation_request
      event = seller_action(cancelled, "accept_cancellation", cancellation_request_id: request.id)
      ongoing = create_order

      assert_equal [ 1, 0 ], RetentionPurge.new(event.created_at + 60.months).orders(nil)
      assert cancelled.reload.anonymized_at?
      assert_nil cancelled.user_id
      assert_nil request.reload.requested_by_id
      assert_nil cancelled.order_items.sole.stock_reservation.reload.actor_id
      assert_equal 0, @slot.reload.anonymized_occupancy_count
      assert_equal @buyer.id, ongoing.reload.user_id
      assert_equal "reserved", ongoing.order_items.sole.stock_reservation.reload.status
    end
  end

  test "definitive refusal is anonymized exactly five years after its event without releasing stock again" do
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      paid = seller_action(order, "mark_paid")
      event = seller_action(order, "refuse", reason_code: "other", reason: "Private refusal explanation")
      refused_at = Time.zone.local(2020, 2, 29, 12)
      OrderEvent.where(id: event.id).update_all(created_at: refused_at)
      deadline = refused_at + 60.months
      OrderNotificationDispatchJob.perform_now
      before_stock = @product.inventory.reload.attributes.slice("on_hand_quantity", "reserved_quantity", "allocated_quantity")
      release_count = StockMovement.where(movement_type: "release").count

      assert_equal [ 0, 0 ], RetentionPurge.new(deadline - Rational(1, 1_000_000)).orders(nil)
      assert_equal @buyer.id, order.reload.user_id
      assert_equal "Private refusal explanation", event.reload.reason
      assert_equal [ 1, 0 ], RetentionPurge.new(deadline).orders(nil)
      assert_equal deadline, order.reload.anonymized_at
      assert_nil order.user_id
      assert_nil order.fulfillment_slot_id
      assert_nil order.summary_digest
      assert_nil order.submission_key
      assert_nil event.reload.reason
      assert_nil event.actor_id
      assert_nil event.session_id
      assert_equal "other", event.reason_code
      assert_equal "refused", order.status
      assert_equal 200, order.total_cents
      assert_equal "Product", order.order_items.sole.product_name
      assert_equal({ "mode" => "pickup", "name" => nil, "location" => nil }, order.summary.fetch("point"))
      assert_not order.summary.key?("user_id")
      assert_not order.summary.key?("cart_id")
      assert_nil order.order_items.sole.stock_reservation.reload.actor_id
      assert_equal "released", order.order_items.sole.stock_reservation.status
      assert_equal before_stock, @product.inventory.reload.attributes.slice(*before_stock.keys)
      assert_equal release_count, StockMovement.where(movement_type: "release").count
      assert_equal 0, @slot.reload.anonymized_occupancy_count
      assert OrderNotification.where(order_id: order.id).all? { |notification| notification.recipient_id.nil? && notification.email_suppressed_at }
      assert OrderPaymentRecord.exists?(order_event_id: paid.id)
      assert_equal [ 0, 0 ], RetentionPurge.new(deadline).orders(nil)
    end
  end

  test "a dispute suspends refusal anonymization beyond five years until released" do
    admin = users(:two)
    admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Key")
    MfaRecoveryCode.generate_for!(user: admin)
    PlatformAdminPromotion.call(user: admin)
    admin_session = admin.sessions.create!(mfa_verified_at: Time.current)
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      event = seller_action(order, "refuse", reason_code: "other", reason: "Private refusal explanation")
      Current.session = admin_session
      hold = RetentionHold.place!(record: order, reason: "Open dispute", actor: admin)
      deadline = event.created_at + 60.months
      assert_equal [ 0, 1 ], RetentionPurge.new(deadline).orders(nil)
      assert_equal [ 0, 1 ], RetentionPurge.new(deadline + 1.year).orders(nil)
      assert_nil order.reload.anonymized_at
      assert_equal @buyer.id, order.user_id
      assert_equal "Private refusal explanation", event.reload.reason

      travel_to deadline + 1.year do
        Current.session = admin.sessions.create!(mfa_verified_at: Time.current)
        hold.release!(actor: admin)
        assert_equal [ 1, 0 ], RetentionPurge.new(Time.current).orders(nil)
      end
      assert order.reload.anonymized_at?
      assert_nil event.reload.reason
      assert_nil hold.reload.placed_by_id
      assert_equal RetentionHold::REDACTED_REASON, hold.reason
    end
  end

  test "a refused status without its definitive refusal event is retained" do
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      Order.where(id: order.id).update_all(status: "refused")
      assert_equal [ 0, 0 ], RetentionPurge.new(20.years.from_now).orders(nil)
      assert_equal @buyer.id, order.reload.user_id
      assert_nil order.anonymized_at
    end
  end

  test "leap day reaches the exact calendar five-year deadline" do
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      seller_action(order, "accept")
      seller_action(order, "prepare")
      seller_action(order, "mark_ready")
      event = seller_action(order, "deliver")
      leap_day = Time.zone.local(2020, 2, 29, 12)
      OrderEvent.where(id: event.id).update_all(created_at: leap_day)
      deadline = Time.zone.local(2025, 2, 28, 12)
      assert_equal [ 0, 0 ], RetentionPurge.new(deadline - 1.second).orders(nil)
      assert_equal [ 1, 0 ], RetentionPurge.new(deadline).orders(nil)
      assert order.reload.anonymized_at?
    end
  end

  test "the scheduled retention job applies the configured order rule and logs only counts" do
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      Current.session = @buyer_session
      request = OrderWorkflow.call(order_id: order.id, actor: @buyer, action: "request_cancellation",
        idempotency_key: "request").order_cancellation_request
      event = seller_action(order, "accept_cancellation", cancellation_request_id: request.id)
      RetentionPurgeJob.perform_now(at: event.created_at + 60.months)
      assert order.reload.anonymized_at?
      log = RetentionPurgeLog.where(category: "orders").order(:id).last
      assert_equal 1, log.purged_count
      assert_equal 0, log.held_count
      assert_not_includes RetentionPurgeLog.column_names, "order_id"
    end
  end

  test "anonymizing a delivery preserves the occupied slot capacity" do
    ActsAsTenant.with_tenant(@shop) do
      @slot.update!(capacity: 1)
      order = create_order
      seller_action(order, "accept")
      seller_action(order, "prepare")
      seller_action(order, "mark_ready")
      event = seller_action(order, "deliver")
      assert_equal [ 1, 0 ], RetentionPurge.new(event.created_at + 60.months).orders(nil)

      other = User.create!(email_address: "other-retention@example.com", password: "password", email_verified_at: Time.current)
      Current.session = other.sessions.create!
      cart = Cart.create!(user: other)
      cart.cart_items.create!(product: @product, quantity: 1)
      preview = OrderSubmission.prepare!(actor: other, cart_id: cart.id, slot_id: @slot.id)
      assert_not AvailableFulfillmentSlotPolicy::Scope.new(other, FulfillmentSlot).resolve.exists?(@slot.id)
      assert_raises(OrderSubmission::Unavailable) { OrderSubmission.call(actor: other, accepted_token: preview.fetch(:token)) }
      assert_equal 1, @slot.reload.anonymized_occupancy_count
      assert_equal BigDecimal("0"), @product.inventory.reload.reserved_quantity
    end
  end

  test "legacy payment events are captured before their operational history is anonymized" do
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      seller_action(order, "mark_paid")
      correction = seller_action(order, "correct_payment", reason: "Legacy private justification")
      OrderPaymentRecord.where(order_id: order.id).delete_all
      seller_action(order, "accept")
      seller_action(order, "prepare")
      seller_action(order, "mark_ready")
      event = seller_action(order, "deliver")

      assert_equal [ 1, 0 ], RetentionPurge.new(event.created_at + 60.months).orders(nil)
      assert_nil correction.reload.reason
      assert_nil correction.actor_id
      accounting = OrderPaymentRecord.find_by!(order_event_id: correction.id)
      assert_equal "Legacy private justification", accounting.reason
      assert_equal @seller.id, accounting.actor_id
      assert_equal correction.created_at, accounting.occurred_at
      assert_raises(ActiveRecord::RecordNotSaved) { accounting.update!(reason: "changed") }
    end
  end

  test "an accounting capture failure rolls back the complete anonymization" do
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      seller_action(order, "mark_paid")
      correction = seller_action(order, "correct_payment", reason: "Private justification")
      OrderPaymentRecord.where(order_id: order.id).delete_all
      OrderEvent.where(id: correction.id).update_all(operation: {})
      seller_action(order, "accept")
      seller_action(order, "prepare")
      seller_action(order, "mark_ready")
      event = seller_action(order, "deliver")

      assert_raises(KeyError) { RetentionPurge.new(event.created_at + 60.months).orders(nil) }
      assert_nil order.reload.anonymized_at
      assert_equal @buyer.id, order.user_id
      assert_equal "Private justification", correction.reload.reason
      assert_empty OrderPaymentRecord.where(order_id: order.id)
      assert_equal 0, @slot.reload.anonymized_occupancy_count
      assert_equal @buyer.id, order.order_items.sole.stock_reservation.reload.actor_id
    end
  end

  test "a terminal status without a completion event is not used as a retention trigger" do
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      Order.where(id: order.id).update_all(status: "cancelled")
      assert_equal [ 0, 0 ], RetentionPurge.new(20.years.from_now).orders(nil)
      assert_equal @buyer.id, order.reload.user_id
      assert_nil order.anonymized_at
    end
  end

  test "anonymization preserves the nonpersonal history of an accepted price proposal" do
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      item = order.order_items.sole
      original_rule = item.price_rule
      proposed = seller_action(order, "propose_price_change", order_item_id: item.id, new_unit_price_cents: 301)
      proposal = proposed.order_price_proposal
      Current.session = @buyer_session
      accepted = OrderWorkflow.call(order_id: order.id, actor: @buyer, action: "accept_price_change",
        idempotency_key: "consent", price_proposal_id: proposal.id)
      seller_action(order, "accept")
      seller_action(order, "prepare")
      seller_action(order, "mark_ready")
      delivered = seller_action(order, "deliver")
      assert_equal [ 1, 0 ], RetentionPurge.new(delivered.created_at + 60.months).orders(nil)

      assert_nil order.reload.user_id
      assert_equal 301, order.total_cents
      assert_equal 200, proposal.reload.old_unit_price_cents
      assert_equal 301, proposal.new_unit_price_cents
      assert_equal original_rule, proposal.old_price_rule
      assert_equal proposal.id, proposed.reload.order_price_proposal_id
      assert_equal proposal.id, accepted.reload.order_price_proposal_id
      assert_nil accepted.actor_id
      assert_equal proposal.id, accepted.operation.fetch("price_proposal_id")
    end
  end

  test "a hold suspends order and later accounting retention and is scoped to the tenant" do
    admin = users(:two)
    admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Key")
    MfaRecoveryCode.generate_for!(user: admin)
    PlatformAdminPromotion.call(user: admin)
    admin_session = admin.sessions.create!(mfa_verified_at: Time.current)
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      paid = seller_action(order, "mark_paid")
      seller_action(order, "accept")
      seller_action(order, "prepare")
      seller_action(order, "mark_ready")
      delivered = seller_action(order, "deliver")
      Current.session = admin_session
      hold = RetentionHold.place!(record: order, reason: "Private dispute", actor: admin)
      deadline = delivered.created_at + 60.months
      assert_equal [ 0, 1 ], RetentionPurge.new(deadline).orders(nil)
      assert_equal @buyer.id, order.reload.user_id
      hold.release!(actor: admin)
      assert_equal [ 1, 0 ], RetentionPurge.new(deadline).orders(nil)
      assert_nil hold.reload.placed_by_id
      assert_equal "[redacted]", hold.reason
      accounting_hold = RetentionHold.place!(record: order.reload, reason: "Accounting dispute", actor: admin)
      assert_equal [ 0, 1 ], RetentionPurge.new(paid.created_at + 120.months).order_payment_records(nil)
      assert OrderPaymentRecord.exists?(order_event_id: paid.id)
      accounting_hold.release!(actor: admin)
      assert_nil accounting_hold.reload.placed_by_id
      assert_equal "[redacted]", accounting_hold.reason
      assert_equal [ 1, 0 ], RetentionPurge.new(paid.created_at + 120.months).order_payment_records(nil)
      other_seller = User.create!(email_address: "other-shop-retention@example.com", password: "password", seller: true)
      other_application = SellerApplication.create!(user: other_seller, status: "accepted")
      other_shop = Shop.create!(user: other_seller, seller_application: other_application, name: "Other shop")
      ActsAsTenant.with_tenant(other_shop) do
        assert_empty Order.where(id: order.id)
        assert_raises(SecurityError) { RetentionHold.place!(record: order, reason: "Wrong tenant", actor: admin) }
      end
      ActsAsTenant.without_tenant do
        assert_raises(SecurityError) { RetentionHold.place!(record: order, reason: "Wrong tenant", actor: admin) }
      end
    end
  end

  test "fulfillment proposal personal data is anonymized with the order and suspended by its hold" do
    admin = users(:two)
    admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Key")
    MfaRecoveryCode.generate_for!(user: admin)
    PlatformAdminPromotion.call(user: admin)
    admin_session = admin.sessions.create!(mfa_verified_at: Time.current)
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      seller_action(order, "accept")
      point = FulfillmentPoint.create!(name: "Private replacement", location: "Private new address", mode: "pickup",
        instructions: "Private access instructions")
      target = point.fulfillment_slots.create!(shop: @shop, starts_at: @slot.starts_at + 1.day,
        ends_at: @slot.ends_at + 1.day, closes_at: @slot.closes_at, capacity: 1)
      proposal = seller_action(order, "propose_fulfillment_change", target_slot_id: target.id,
        final_fulfillment_at: target.starts_at.iso8601(6), reason: "Private change reason").order_fulfillment_proposal
      Current.session = @buyer_session
      OrderWorkflow.call(order_id: order.id, actor: @buyer, action: "accept_fulfillment_change",
        idempotency_key: "consent", fulfillment_proposal_id: proposal.id)
      seller_action(order, "prepare")
      seller_action(order, "mark_ready")
      event = seller_action(order, "deliver")
      Current.session = admin_session
      hold = RetentionHold.place!(record: order, reason: "Dispute", actor: admin)
      deadline = event.created_at + 60.months
      assert_equal [ 0, 1 ], RetentionPurge.new(deadline).orders(nil)
      assert_equal "Private change reason", proposal.reload.reason
      hold.release!(actor: admin)
      assert_equal [ 1, 0 ], RetentionPurge.new(deadline).orders(nil)
      assert_nil proposal.reload.reason
      assert_nil proposal.source_slot_id
      assert_nil proposal.target_slot_id
      assert_equal "accepted", proposal.status
      assert_not_includes proposal.original_fulfillment.to_json, "Private"
      assert_not_includes proposal.proposed_fulfillment.to_json, "Private"
      assert_not_includes order.reload.confirmed_fulfillment.to_json, "Private"
      assert_equal 1, target.reload.anonymized_occupancy_count
      assert_equal 0, @slot.reload.anonymized_occupancy_count
      assert_equal [ 0, 0 ], RetentionPurge.new(deadline).orders(nil)
    end
  end

  test "fulfillment notifications email only concerned parties and suppress an obsolete invitation" do
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      seller_action(order, "accept")
      seller_action(order, "prepare")
      seller_action(order, "mark_ready")
      point = FulfillmentPoint.create!(name: "Delivery", mode: "delivery", location: "Delivery address")
      target = point.fulfillment_slots.create!(shop: @shop,
        starts_at: @slot.starts_at + 1.day, ends_at: @slot.ends_at + 1.day, closes_at: @slot.closes_at, capacity: 1)
      event = seller_action(order, "propose_fulfillment_change", target_slot_id: target.id,
        final_fulfillment_at: target.starts_at.iso8601(6), reason: "Access closed")
      OrderNotificationDispatchJob.perform_now
      invitation = OrderNotification.find_by!(order_event: event)
      assert_equal @buyer.id, invitation.recipient_id
      assert_emails 1 do
        OrderNotificationEmailJob.perform_now(@shop.id, invitation.id)
      end
      assert_includes ActionMailer::Base.deliveries.last.body.to_s, "Access closed"
      Current.session = @buyer_session
      consent = OrderWorkflow.call(order_id: order.id, actor: @buyer, action: "accept_fulfillment_change",
        fulfillment_proposal_id: event.order_fulfillment_proposal_id, idempotency_key: "consent")
      2.times { OrderNotificationDispatchJob.perform_now }
      notifications = OrderNotification.where(order_event: consent).order(:id).to_a
      assert_equal [ @buyer.id, @seller.id ].sort, notifications.map(&:recipient_id).sort
      notifications.each do |notification|
        assert_includes notification.message, I18n.t("fulfillment.delivery_preparation_resumed")
      end
      assert_emails 2 do
        notifications.each { |notification| OrderNotificationEmailJob.perform_now(@shop.id, notification.id) }
      end
      ActionMailer::Base.deliveries.last(2).each do |mail|
        assert_includes mail.body.to_s, I18n.t("fulfillment.delivery_preparation_resumed")
      end
      assert_no_emails do
        notifications.each { |notification| OrderNotificationEmailJob.perform_now(@shop.id, notification.id) }
      end

      Current.session = @seller_session
      obsolete = OrderWorkflow.call(order_id: order.id, actor: @seller, action: "propose_fulfillment_change",
        target_slot_id: target.id, final_fulfillment_at: (target.starts_at + 1.minute).iso8601(6),
        reason: "Another time", idempotency_key: "another-proposal")
      OrderNotificationDispatchJob.perform_now
      obsolete_invitation = OrderNotification.find_by!(order_event: obsolete)
      OrderWorkflow.call(order_id: order.id, actor: @seller, action: "withdraw_fulfillment_change",
        fulfillment_proposal_id: obsolete.order_fulfillment_proposal_id, idempotency_key: "withdraw")
      assert_no_emails { OrderNotificationEmailJob.perform_now(@shop.id, obsolete_invitation.id) }
      assert obsolete_invitation.reload.email_suppressed_at?
      seller_action(order, "dispatch")
      contact = seller_action(order, "report_fulfillment_incident", reason: "Individual contact after dispatch")
      OrderNotificationDispatchJob.perform_now
      notification = OrderNotification.find_by!(order_event: contact)
      assert_equal @buyer.id, notification.recipient_id
      assert_emails 1 do
        OrderNotificationEmailJob.perform_now(@shop.id, notification.id)
      end
      assert_includes ActionMailer::Base.deliveries.last.body.to_s, "Individual contact after dispatch"
      assert_equal "in_delivery", order.reload.status
    end
  end

  private
    def create_order
      Current.session = @buyer_session
      @cart.cart_items.create!(product: @product, quantity: 1)
      preview = OrderSubmission.prepare!(actor: @buyer, cart_id: @cart.id, slot_id: @slot.id)
      OrderSubmission.call(actor: @buyer, accepted_token: preview.fetch(:token))
    end

    def seller_action(order, action, **options)
      Current.session = @seller_session
      if action == "accept"
        options[:final_fulfillment_at] = order.summary.fetch("slot").fetch("starts_at")
        options[:final_fulfillment] = order.summary.slice("point", "slot_id", "slot")
      end
      OrderWorkflow.call(order_id: order.id, actor: @seller, action: action, idempotency_key: action, **options)
    end
end
