require "test_helper"

class OrderNotificationTest < ActiveJob::TestCase
  include ActionMailer::TestHelper

  setup do
    @seller = users(:one)
    @seller.update!(seller: true)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Notification shop")
    @buyer = User.create!(email_address: "notification-buyer@example.com", password: "password", email_verified_at: Time.current)
    @other = User.create!(email_address: "notification-other@example.com", password: "password", email_verified_at: Time.current)
    @seller_session = @seller.sessions.create!
    @buyer_session = @buyer.sessions.create!
    Current.session = @seller_session
    ActsAsTenant.with_tenant(@shop) do
      @product = Product.create!(name: "Private product", unit_code: "piece", minimum_quantity: 1, quantity_step: 1, published: true)
      ProductPricing.replace_rules!(product: @product, actor: @seller, values: { "base" => "2.00" })
      ProductInventory.adjust!(product: @product, quantity: 5, movement_type: "receipt", reason: "Receipt", actor: @seller)
      point = FulfillmentPoint.create!(name: "Farm", mode: "pickup", location: "Private address")
      @slot = point.fulfillment_slots.create!(shop: @shop, starts_at: 4.days.from_now,
        ends_at: 4.days.from_now + 1.hour, closes_at: 3.days.from_now, capacity: 1)
      cart = Cart.create!(user: @buyer)
      cart.cart_items.create!(product: @product, quantity: 2)
      Current.session = @buyer_session
      summary = OrderSubmission.prepare!(actor: @buyer, cart_id: cart.id, slot_id: @slot.id)
      @order = OrderSubmission.call(actor: @buyer, accepted_token: summary.fetch(:token))
    end
    OrderNotificationDispatchJob.perform_now
  end

  teardown { Current.reset }

  test "submission and seller decisions create private idempotent notifications" do
    ActsAsTenant.with_tenant(@shop) do
      submitted = OrderNotification.find_by!(kind: "submit")
      assert_equal @seller.id, submitted.recipient_id
      event = seller_action("refuse", "refuse", reason_code: "other", reason: "Private explanation")
      assert_equal event.id, seller_action("refuse", "refuse", reason_code: "other", reason: "Private explanation").id
      OrderNotificationDispatchJob.perform_now
      notification = OrderNotification.find_by!(kind: "refuse")
      assert_equal @buyer.id, notification.recipient_id
      assert PersonalNotification.exists?(user: @buyer, kind: "order", order_notification: notification)
      assert_includes notification.message, "Private explanation"
      assert_equal [ notification.id ], OrderNotificationPolicy::Scope.new(@buyer, OrderNotification).resolve.pluck(:id)
      assert_equal [ submitted.id ], OrderNotificationPolicy::Scope.new(@seller, OrderNotification).resolve.pluck(:id)
      assert_empty OrderNotificationPolicy::Scope.new(@other, OrderNotification).resolve
      assert_not OrderNotificationPolicy.new(@other, notification).show?
      assert OrderNotificationPolicy.new(@buyer, notification).show?
      assert_equal 2, OrderNotification.count
    end
  end

  test "price proposal and buyer decision notify only the concerned parties" do
    ActsAsTenant.with_tenant(@shop) do
      item = @order.order_items.sole
      proposal_event = seller_action("propose_price_change", "proposal", order_item_id: item.id, new_unit_price_cents: 250)
      OrderNotificationDispatchJob.perform_now
      proposal_notice = OrderNotification.find_by!(order_event: proposal_event)
      assert_equal @buyer.id, proposal_notice.recipient_id
      assert_equal "propose_price_change", proposal_notice.kind
      assert_includes proposal_notice.message, "sans votre accord"
      assert_emails(1) { OrderNotificationEmailJob.perform_now(@shop.id, proposal_notice.id) }
      assert_equal [ @buyer.email_address ], ActionMailer::Base.deliveries.last.to
      assert_includes ActionMailer::Base.deliveries.last.body.decoded, "sans votre accord"

      Current.session = @buyer_session
      decision = OrderWorkflow.call(order_id: @order.id, actor: @buyer, action: "accept_price_change",
        idempotency_key: "consent", price_proposal_id: proposal_event.order_price_proposal_id)
      OrderNotificationDispatchJob.perform_now
      decision_notice = OrderNotification.find_by!(order_event: decision)
      assert_equal @seller.id, decision_notice.recipient_id
      assert_equal "accept_price_change", decision_notice.kind
      assert_emails(1) { OrderNotificationEmailJob.perform_now(@shop.id, decision_notice.id) }
      assert_equal [ @seller.email_address ], ActionMailer::Base.deliveries.last.to
      assert_empty OrderNotificationPolicy::Scope.new(@other, OrderNotification).resolve
      assert_not_includes OrderNotificationPolicy::Scope.new(@seller, OrderNotification).resolve, proposal_notice
      assert_not_includes OrderNotificationPolicy::Scope.new(@buyer, OrderNotification).resolve, decision_notice
    end
  end

  test "mandatory mail uses only verified recipient addresses and replay does not resend" do
    ActsAsTenant.with_tenant(@shop) do
      @seller.update!(service_email_notifications: false, secondary_email_address: "secondary@example.com",
        secondary_email_verified_at: Time.current)
      notification = OrderNotification.find_by!(kind: "submit")
      assert PersonalNotification.exists?(user: @seller, kind: "order", order_notification: notification)
      assert_emails(1) { OrderNotificationEmailJob.perform_now(@shop.id, notification.id) }
      mail = ActionMailer::Base.deliveries.last
      assert_equal [ @seller.email_address, "secondary@example.com" ], mail.to
      assert_not_includes mail.body.encoded, @buyer.email_address
      assert_not_includes mail.body.encoded, @product.name
      assert_not_includes mail.body.encoded, "Private address"
      assert notification.reload.email_delivered_at
      assert_equal 1, notification.email_attempts
      assert_no_emails { OrderNotificationEmailJob.perform_now(@shop.id, notification.id) }
    end
  end

  test "suspended buyers still receive mandatory order delivery and billing mail without cancelling their order" do
    ActsAsTenant.with_tenant(@shop) do
      events = [ seller_action("accept", "suspended-accept") ]
      seller_action("prepare", "suspended-prepare")
      events << seller_action("mark_ready", "suspended-ready")
      events << seller_action("mark_paid", "suspended-paid")
      status = @order.reload.status
      @buyer.update!(moderation_suspended_at: Time.current, service_email_notifications: false)
      assert_not @buyer.active?
      assert @buyer.personal_history_access?
      OrderNotificationDispatchJob.perform_now
      notifications = events.map { |event| OrderNotification.find_by!(order_event: event, recipient: @buyer) }

      assert_emails 3 do
        notifications.each { |notification| OrderNotificationEmailJob.perform_now(@shop.id, notification.id) }
      end
      notifications.zip(%w[order delivery billing]).each do |notification, kind|
        assert notification.reload.email_delivered_at
        assert_nil notification.email_suppressed_at
        assert PersonalNotification.exists?(user: @buyer, kind:, order_notification: notification)
      end
      assert_no_emails do
        notifications.each { |notification| OrderNotificationEmailJob.perform_now(@shop.id, notification.id) }
      end
      assert_equal status, @order.reload.status
      assert OrderPolicy.new(@buyer, @order).show?
    end
  end

  test "refusal emails include each reason and keep other text private and inert" do
    ActsAsTenant.with_tenant(@shop) do
      OrderWorkflow::REFUSAL_REASONS.each_with_index do |code, index|
        if index.positive?
          cart = Cart.find_by!(user: @buyer)
          cart.cart_items.create!(product: @product, quantity: 1)
          Current.session = @buyer_session
          preview = OrderSubmission.prepare!(actor: @buyer, cart_id: cart.id, slot_id: @slot.id)
          @order = OrderSubmission.call(actor: @buyer, accepted_token: preview.fetch(:token))
        end
        detail = code == "other" ? "<script>alert('private')</script>" : nil
        event = seller_action("refuse", "refuse", reason_code: code, reason: detail)
        OrderNotificationDispatchJob.perform_now
        notification = OrderNotification.find_by!(order_event: event)
        assert_equal @buyer.id, notification.recipient_id
        assert_emails(1) { OrderNotificationEmailJob.perform_now(@shop.id, notification.id) }
        mail = ActionMailer::Base.deliveries.last
        assert_equal [ @buyer.email_address ], mail.to
        assert_nil mail.cc
        assert_nil mail.bcc
        assert_equal "text/plain", mail.mime_type
        assert_nil mail.html_part
        assert_includes mail.body.decoded, I18n.t("order_notifications.refusal_reasons.#{code}")
        assert_includes mail.body.decoded, detail if detail
        assert_not_includes mail.to, @other.email_address
        assert_empty OrderNotificationPolicy::Scope.new(@other, OrderNotification).resolve
      end
    end
  end

  test "cancellation refusal and payment correction emails include their private reason" do
    ActsAsTenant.with_tenant(@shop) do
      Current.session = @buyer_session
      request = OrderWorkflow.call(order_id: @order.id, actor: @buyer, action: "request_cancellation",
        idempotency_key: "request").order_cancellation_request
      denial = seller_action("deny_cancellation", "deny", cancellation_request_id: request.id, reason: "Private refusal")
      seller_action("mark_paid", "paid")
      correction = seller_action("correct_payment", "correct", reason: "Private correction")
      @buyer.update!(service_email_notifications: false)
      2.times { OrderNotificationDispatchJob.perform_now }
      { denial => "Private refusal", correction => "Private correction" }.each do |event, reason|
        notification = OrderNotification.find_by!(order_event: event)
        assert_equal @buyer.id, notification.recipient_id
        expected_kind = event.action == "correct_payment" ? "billing" : "order"
        assert PersonalNotification.exists?(user: @buyer, kind: expected_kind, order_notification: notification)
        assert_equal 1, OrderNotification.where(order_event: event).count
        assert_emails(1) { OrderNotificationEmailJob.perform_now(@shop.id, notification.id) }
        mail = ActionMailer::Base.deliveries.last
        assert_equal [ @buyer.email_address ], mail.to
        assert_equal "text/plain", mail.mime_type
        assert_includes mail.body.decoded, reason
        assert_not_includes mail.to, @other.email_address
      end
      assert_empty OrderNotificationPolicy::Scope.new(@other, OrderNotification).resolve
      assert_equal "reserved", @order.order_items.sole.stock_reservation.reload.status
      assert Order.occupying_slot.exists?(@order.id)
      assert_empty StockMovement.where(movement_type: %w[release allocation fulfillment])
    end
  end

  test "acceptance communicates confirmed fulfillment only to the buyer" do
    ActsAsTenant.with_tenant(@shop) do
      assert_nil @order.reload.confirmed_fulfillment
      event = seller_action("accept", "accept")
      OrderNotificationDispatchJob.perform_now
      notification = OrderNotification.find_by!(order_event: event)
      assert_equal @buyer.id, notification.recipient_id
      assert_includes notification.message, "Remise confirmée"
      assert_includes notification.message, @order.reload.confirmed_fulfillment_at.utc.iso8601(6)
      assert_includes notification.message, "Private address"
      assert_emails(1) { OrderNotificationEmailJob.perform_now(@shop.id, notification.id) }
      mail = ActionMailer::Base.deliveries.last
      assert_equal [ @buyer.email_address ], mail.to
      assert_equal "text/plain", mail.mime_type
      assert_includes mail.body.decoded, "Private address"
      assert_includes mail.body.decoded, @order.confirmed_fulfillment_at.utc.iso8601(6)
      assert_empty OrderNotificationPolicy::Scope.new(@other, OrderNotification).resolve
    end
  end

  test "delivery state retains both mandatory mail and private app notification despite optional optout" do
    ActsAsTenant.with_tenant(@shop) do
      @buyer.update!(service_email_notifications: false)
      seller_action("accept", "accept-delivery")
      seller_action("prepare", "prepare-delivery")
      event = seller_action("mark_ready", "ready-delivery")
      OrderNotificationDispatchJob.perform_now
      notification = OrderNotification.find_by!(order_event: event)
      assert PersonalNotification.exists?(user: @buyer, kind: "delivery", order_notification: notification)
      assert_emails(1) { OrderNotificationEmailJob.perform_now(@shop.id, notification.id) }
      assert_no_emails { OrderNotificationEmailJob.perform_now(@shop.id, notification.id) }
    end
  end

  test "verified address availability is rechecked without sending to an unverified address" do
    ActsAsTenant.with_tenant(@shop) do
      notification = OrderNotification.find_by!(kind: "submit")
      @seller.update!(email_verified_at: nil)
      assert_no_emails { OrderNotificationEmailJob.perform_now(@shop.id, notification.id) }
      assert_equal "NoVerifiedAddress", notification.reload.last_email_error
      assert_nil notification.email_delivered_at
      @seller.update!(email_verified_at: Time.current)
      travel 1.hour + 1.second do
        assert_emails(1) { OrderNotificationEmailJob.perform_now(@shop.id, notification.id) }
      end
    end
  end

  test "24 and 48 hour order reminders are exact idempotent and never release stock or capacity" do
    ActsAsTenant.with_tenant(@shop) do
      deadline = @order.created_at + 24.hours
      travel_to(deadline - Rational(1, 1_000_000), with_usec: true) do
        OrderNotificationDispatchJob.perform_now
        assert_not OrderNotification.exists?(kind: "order_reminder_24")
      end
      travel_to(deadline, with_usec: true) do
        2.times { OrderNotificationDispatchJob.perform_now }
        assert_equal 1, OrderNotification.where(kind: "order_reminder_24", recipient: @seller).count
        assert_not OrderNotification.exists?(kind: "order_unanswered_48")
      end
      travel_to(@order.created_at + 48.hours, with_usec: true) do
        2.times { OrderNotificationDispatchJob.perform_now }
        assert_equal 1, OrderNotification.where(kind: "order_unanswered_48", recipient: @buyer).count
        assert_includes OrderNotification.find_by!(kind: "order_unanswered_48").message, "support"
      end
      assert_equal "submitted", @order.reload.status
      assert_equal "reserved", @order.order_items.sole.stock_reservation.reload.status
      assert_equal BigDecimal("2"), @product.inventory.reload.reserved_quantity
      assert Order.occupying_slot.exists?(@order.id)
      assert_empty StockMovement.where(movement_type: %w[release allocation fulfillment])
    end
  end

  test "an early queued reminder cannot be emailed before its deadline" do
    ActsAsTenant.with_tenant(@shop) do
      reminder = OrderNotificationRecorder.call(event: @order.order_events.find_by!(action: "submit"), kind: "order_reminder_24")
      assert_no_emails { OrderNotificationEmailJob.perform_now(@shop.id, reminder.id) }
      assert_equal @order.created_at + 24.hours, reminder.reload.next_email_attempt_at
      travel_to(@order.created_at + 24.hours, with_usec: true) do
        assert_emails(1) { OrderNotificationEmailJob.perform_now(@shop.id, reminder.id) }
      end
    end
  end

  test "cancellation reminders use the request date and leave allocated stock untouched" do
    ActsAsTenant.with_tenant(@shop) do
      seller_action("accept", "accept")
      Current.session = @buyer_session
      event = OrderWorkflow.call(order_id: @order.id, actor: @buyer, action: "request_cancellation", idempotency_key: "request")
      request = event.order_cancellation_request
      travel_to(request.created_at + 24.hours - Rational(1, 1_000_000), with_usec: true) do
        OrderNotificationDispatchJob.perform_now
        assert_not OrderNotification.exists?(kind: "cancellation_reminder_24")
      end
      travel_to(request.created_at + 24.hours, with_usec: true) do
        OrderNotificationDispatchJob.perform_now
        assert_equal @seller.id, OrderNotification.find_by!(kind: "cancellation_reminder_24").recipient_id
        assert_not OrderNotification.exists?(kind: "cancellation_unanswered_48")
      end
      travel_to(request.created_at + 48.hours, with_usec: true) do
        2.times { OrderNotificationDispatchJob.perform_now }
        assert_equal 1, OrderNotification.where(kind: "cancellation_unanswered_48", recipient: @buyer).count
      end
      assert_equal "pending", request.reload.status
      assert_equal "accepted", @order.reload.status
      assert_equal BigDecimal("2"), @product.inventory.reload.allocated_quantity
      assert Order.occupying_slot.exists?(@order.id)
      assert_empty StockMovement.where(movement_type: %w[release fulfillment])
    end
  end

  test "decision before a deadline or email delivery suppresses stale reminders" do
    ActsAsTenant.with_tenant(@shop) do
      travel_to(@order.created_at + 24.hours, with_usec: true) { OrderNotificationDispatchJob.perform_now }
      reminder = OrderNotification.find_by!(kind: "order_reminder_24")
      seller_action("accept", "accept")
      assert_no_emails { OrderNotificationEmailJob.perform_now(@shop.id, reminder.id) }
      assert reminder.reload.email_suppressed_at
      travel_to(@order.created_at + 48.hours, with_usec: true) { OrderNotificationDispatchJob.perform_now }
      assert_not OrderNotification.exists?(kind: "order_unanswered_48")

      Current.session = @buyer_session
      request = OrderWorkflow.call(order_id: @order.id, actor: @buyer, action: "request_cancellation",
        idempotency_key: "request").order_cancellation_request
      travel_to(request.created_at + 24.hours, with_usec: true) { OrderNotificationDispatchJob.perform_now }
      cancellation_reminder = OrderNotification.find_by!(kind: "cancellation_reminder_24")
      event = seller_action("deny_cancellation", "deny", cancellation_request_id: request.id, reason: "Motif privé")
      OrderNotificationDispatchJob.perform_now
      assert_includes OrderNotification.find_by!(order_event: event).message, "Motif privé"
      assert_no_emails { OrderNotificationEmailJob.perform_now(@shop.id, cancellation_reminder.id) }
      assert cancellation_reminder.reload.email_suppressed_at
      travel_to(request.created_at + 48.hours, with_usec: true) { OrderNotificationDispatchJob.perform_now }
      assert_not OrderNotification.exists?(kind: "cancellation_unanswered_48")
      assert_equal "accepted", @order.reload.status
    end
  end

  test "a refused order and accepted cancellation never generate later reminders" do
    ActsAsTenant.with_tenant(@shop) do
      seller_action("refuse", "refuse", reason_code: "unavailable")
      travel_to(@order.created_at + 48.hours, with_usec: true) { OrderNotificationDispatchJob.perform_now }
      assert_not OrderNotification.exists?(kind: %w[order_reminder_24 order_unanswered_48])
      assert_equal "refused", @order.reload.status
      assert_equal BigDecimal("0"), @product.inventory.reload.reserved_quantity
    end
  end

  test "accepted cancellation prevents later cancellation reminders" do
    ActsAsTenant.with_tenant(@shop) do
      Current.session = @buyer_session
      request = OrderWorkflow.call(order_id: @order.id, actor: @buyer, action: "request_cancellation",
        idempotency_key: "request").order_cancellation_request
      seller_action("accept_cancellation", "cancel", cancellation_request_id: request.id)
      travel_to(request.created_at + 48.hours, with_usec: true) { OrderNotificationDispatchJob.perform_now }
      assert_not OrderNotification.exists?(kind: %w[cancellation_reminder_24 cancellation_unanswered_48])
      assert_equal "cancelled", @order.reload.status
      assert_equal BigDecimal("0"), @product.inventory.reload.reserved_quantity
      assert_not Order.occupying_slot.exists?(@order.id)
    end
  end

  test "notification recipient and event type cannot be reassigned to another buyer" do
    ActsAsTenant.with_tenant(@shop) do
      event = @order.order_events.find_by!(action: "submit")
      invalid = OrderNotification.new(order: @order, order_event: event, recipient: @other, kind: "submit")
      assert_not invalid.valid?
      wrong_kind = OrderNotification.new(order: @order, order_event: event, recipient: @buyer, kind: "refuse")
      assert_not wrong_kind.valid?
      assert_empty OrderNotificationPolicy::Scope.new(@other, OrderNotification).resolve
    end
  end

  test "a transient delivery error is recorded and retried without storing the error message" do
    ActsAsTenant.with_tenant(@shop) do
      notification = OrderNotification.find_by!(kind: "submit")
      begin
        previous = OrderNotificationMailer.perform_deliveries
        OrderNotificationMailer.perform_deliveries = false
        OrderNotificationEmailJob.perform_now(@shop.id, notification.id)
      ensure
        OrderNotificationMailer.perform_deliveries = previous
      end
      assert_equal 1, notification.reload.email_attempts
      assert_equal "RuntimeError", notification.last_email_error
      assert_nil notification.email_delivered_at
      assert_no_emails { OrderNotificationEmailJob.perform_now(@shop.id, notification.id) }
      travel 61.seconds do
        assert_emails(1) { OrderNotificationEmailJob.perform_now(@shop.id, notification.id) }
      end
      assert_equal 2, notification.reload.email_attempts
      assert_nil notification.last_email_error
    end
  end

  private
    def seller_action(action, key, **options)
      Current.session = @seller_session
      if action == "accept"
        options[:final_fulfillment_at] = @order.summary.fetch("slot").fetch("starts_at")
        options[:final_fulfillment] = @order.summary.slice("point", "slot_id", "slot")
      end
      OrderWorkflow.call(order_id: @order.id, actor: @seller, action: action, idempotency_key: key, **options)
    end
end
