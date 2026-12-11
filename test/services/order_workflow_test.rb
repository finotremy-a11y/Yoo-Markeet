require "test_helper"

class OrderWorkflowTest < ActiveSupport::TestCase
  setup do
    @previous_fiscal_flag = Rails.configuration.x.fiscal_confirmation_enabled
    @seller = users(:one)
    @seller.update!(seller: true)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Workflow shop")
    @buyer = User.create!(email_address: "workflow-buyer@example.com", password: "password", email_verified_at: Time.current)
    @other = User.create!(email_address: "workflow-other@example.com", password: "password", email_verified_at: Time.current)
    @seller_session = @seller.sessions.create!
    @buyer_session = @buyer.sessions.create!
    @other_session = @other.sessions.create!
    Current.session = @seller_session
    ActsAsTenant.with_tenant(@shop) do
      @products = 2.times.map do |index|
        product = Product.create!(name: "Workflow #{index}", unit_code: "piece", minimum_quantity: 1,
          quantity_step: 1, published: true)
        ProductPricing.replace_rules!(product: product, actor: @seller, values: { "base" => "2.00" })
        ProductInventory.adjust!(product: product, quantity: "20", movement_type: "receipt", reason: "Receipt", actor: @seller)
        product
      end
      @point = FulfillmentPoint.create!(name: "Farm", mode: "pickup", location: "Farm", fee_cents: 0)
      @slot = @point.fulfillment_slots.create!(shop: @shop, starts_at: 2.days.from_now,
        ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 10)
      @cart = Cart.create!(user: @buyer)
    end
  end

  teardown do
    Rails.configuration.x.fiscal_confirmation_enabled = @previous_fiscal_flag
    Current.reset
  end

  test "fiscal revision acceptance is bound to the displayed document and retained in its event" do
    Rails.configuration.x.fiscal_confirmation_enabled = true
    ActsAsTenant.with_tenant(@shop) do
      product = @products.first
      product.update!(tax_rate_percent: BigDecimal("5.5"), tax_treatment: "taxable")
      ProductPricing.replace_rules!(product:, actor: @seller, values: {
        "base" => "2.00", "base_basis" => "ht", "base_gross_ht" => "2.00"
      })
      order = create_order
      original = order.summary.fetch("fiscal_confirmation").deep_dup
      proposal = seller_action(order, "propose_price_change", "fiscal-review",
        order_item_id: order.order_items.sole.id, new_unit_price_cents: 300,
        new_price_fiscal_attributes: { gross_unit_ht_cents: 300, discount_unit_ht_cents: nil,
          discount_percent: nil }).order_price_proposal
      pre_reload_digest = FiscalConfirmationDigest.call(confirmation: proposal.new_price_rule.fetch("fiscal_confirmation"),
        proposal_id: proposal.id, order_id: order.id)
      proposal.reload
      confirmation = proposal.new_price_rule.fetch("fiscal_confirmation")
      assert_equal 317, confirmation.fetch("total_ttc_cents")
      digest = FiscalConfirmationDigest.call(confirmation:, proposal_id: proposal.id, order_id: order.id)
      assert_equal pre_reload_digest, digest
      legacy_digest = Digest::SHA256.hexdigest(confirmation.to_json)
      assert_raises(OrderWorkflow::FiscalConfirmationRefreshRequired) do
        buyer_action(order, "accept_price_change", "old-form", price_proposal_id: proposal.id,
          fiscal_confirmation_digest: legacy_digest)
      end
      assert_equal "pending", proposal.reload.status
      assert_equal 200, order.reload.total_cents
      assert_raises(OrderWorkflow::FiscalConfirmationRefreshRequired) do
        buyer_action(order, "accept_price_change", "wrong-version", price_proposal_id: proposal.id,
          fiscal_confirmation_digest: digest.sub("v1:", "v2:"))
      end
      assert_raises(OrderWorkflow::InvalidOperation) do
        buyer_action(order, "accept_price_change", "missing-digest", price_proposal_id: proposal.id)
      end
      assert_equal original, order.reload.summary.fetch("fiscal_confirmation")
      event = buyer_action(order, "accept_price_change", "accepted-digest", price_proposal_id: proposal.id,
        fiscal_confirmation_digest: digest)
      assert_equal confirmation, order.reload.summary.fetch("fiscal_confirmation")
      assert_equal confirmation, event.operation.fetch("fiscal_confirmation")
      assert_equal original, order.order_events.find_by!(action: "submit").operation.fetch("fiscal_confirmation")
      assert_equal event.id, buyer_action(order, "accept_price_change", "accepted-digest",
        price_proposal_id: proposal.id, fiscal_confirmation_digest: FiscalConfirmationDigest.call(confirmation:,
          proposal_id: proposal.id, order_id: order.id)).id
      historical_operation = event.operation.merge("fiscal_confirmation_digest" => legacy_digest)
      OrderEvent.where(id: event.id).update_all(operation: historical_operation)
      assert_equal event.id, buyer_action(order, "accept_price_change", "accepted-digest",
        price_proposal_id: proposal.id, fiscal_confirmation_digest: legacy_digest).id
      assert_equal historical_operation, event.reload.operation
    end
  end

  test "a changed persisted fiscal proposal cannot reuse an earlier presentation" do
    Rails.configuration.x.fiscal_confirmation_enabled = true
    ActsAsTenant.with_tenant(@shop) do
      product = @products.first
      product.update!(tax_rate_percent: BigDecimal("5.5"), tax_treatment: "taxable")
      ProductPricing.replace_rules!(product:, actor: @seller, values: {
        "base" => "2.00", "base_basis" => "ht", "base_gross_ht" => "2.00"
      })
      order = create_order
      proposal = seller_action(order, "propose_price_change", "changed-proposal",
        order_item_id: order.order_items.sole.id, new_unit_price_cents: 300,
        new_price_fiscal_attributes: { gross_unit_ht_cents: 300, discount_unit_ht_cents: nil,
          discount_percent: nil }).order_price_proposal.reload
      confirmation = proposal.new_price_rule.fetch("fiscal_confirmation")
      digest = FiscalConfirmationDigest.call(confirmation:, proposal_id: proposal.id, order_id: order.id)
      altered = proposal.new_price_rule.deep_dup
      altered["fiscal_confirmation"]["total_ttc_cents"] += 1
      OrderPriceProposal.where(id: proposal.id).update_all(new_price_rule: altered)
      assert_raises(OrderWorkflow::InvalidOperation) do
        buyer_action(order, "accept_price_change", "stale-form", price_proposal_id: proposal.id,
          fiscal_confirmation_digest: digest)
      end
      assert_equal "pending", proposal.reload.status
      assert_equal 200, order.reload.total_cents
      assert_empty order.order_events.where(action: "accept_price_change")
    end
  end

  test "canonical fiscal digest is independent of jsonb object order and bound to the proposal" do
    before = { "z" => [ { "b" => 2, "a" => 1 } ], "a" => "0.5" }
    after = { "a" => "0.5", "z" => [ { "a" => 1, "b" => 2 } ] }
    first = FiscalConfirmationDigest.call(confirmation: before, proposal_id: 1, order_id: 2)
    assert_match(/\Av1:[0-9a-f]{64}\z/, first)
    assert_equal first, FiscalConfirmationDigest.call(confirmation: after, proposal_id: 1, order_id: 2)
    assert_not_equal first, FiscalConfirmationDigest.call(confirmation: after, proposal_id: 2, order_id: 2)
    assert_not_equal first, FiscalConfirmationDigest.call(confirmation: after, proposal_id: 1, order_id: 3)
    assert_raises(ArgumentError) do
      FiscalConfirmationDigest.call(confirmation: { "amount" => 1.0 }, proposal_id: 1, order_id: 2)
    end
  end

  test "an obsolete seller context cannot apply an order event" do
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      @seller_session.update!(selected_shop_id: @shop.id, shop_context_version: 2)
      Current.set(shop_context_snapshot: [ @seller_session.id, @shop.id, 1 ]) do
        assert_no_difference "OrderEvent.count" do
          assert_raises(ShopSelection::StaleContext) { seller_action(order, "accept", "stale-context") }
        end
      end
      assert_equal "submitted", order.reload.status
    end
  end

  test "pickup transitions are historized and ongoing excludes only terminal states" do
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      assert Order.ongoing.exists?(order.id)
      event = seller_action(order, "accept", "accept")
      assert_equal "submitted", event.from_status
      assert_equal "accepted", event.to_status
      assert_equal @seller.id, event.actor_id
      assert_equal @seller_session.id, event.session_id
      assert_equal "seller", event.actor_role
      assert_equal "allocated", order.order_items.sole.stock_reservation.reload.status
      assert_equal BigDecimal("1"), @products.first.inventory.reload.allocated_quantity
      assert Order.ongoing.exists?(order.id)
      seller_action(order, "prepare", "prepare")
      assert Order.ongoing.exists?(order.id)
      seller_action(order, "mark_ready", "ready")
      assert Order.ongoing.exists?(order.id)
      delivered = seller_action(order, "deliver", "deliver")
      assert_equal "delivered", order.reload.status
      assert_not Order.ongoing.exists?(order.id)
      assert Order.occupying_slot.exists?(order.id)
      assert_equal BigDecimal("19"), @products.first.inventory.reload.on_hand_quantity
      assert_equal BigDecimal("0"), @products.first.inventory.allocated_quantity
      assert_equal "fulfilled", order.order_items.sole.stock_reservation.reload.status
      assert_equal delivered.id, seller_action(order, "deliver", "deliver").id
      assert_equal %w[submit accept prepare mark_ready deliver], order.order_events.order(:id).pluck(:action)
      assert_equal 1, StockMovement.where(movement_type: "fulfillment").count
      assert_raises(ActiveRecord::RecordNotSaved) { delivered.update!(action: "changed") }
      assert_raises(OrderWorkflow::InvalidTransition) { seller_action(order, "deliver", "another-delivery") }
      assert_raises(OrderWorkflow::InvalidTransition) { buyer_action(order, "request_cancellation", "late") }
    end
  end

  test "delivery orders use dispatch instead of pickup readiness" do
    ActsAsTenant.with_tenant(@shop) do
      @point.update!(mode: "delivery")
      order = create_order
      seller_action(order, "accept", "accept")
      seller_action(order, "prepare", "prepare")
      assert_raises(OrderWorkflow::InvalidTransition) { seller_action(order, "mark_ready", "wrong") }
      seller_action(order, "dispatch", "dispatch")
      assert Order.ongoing.exists?(order.id)
      seller_action(order, "deliver", "deliver")
      assert_equal "delivered", order.reload.status
      assert_not Order.ongoing.exists?(order.id)
    end
  end

  test "moderating a product does not cancel an accepted order or release its allocation" do
    admin = users(:two)
    admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Key")
    MfaRecoveryCode.generate_for!(user: admin)
    PlatformAdminPromotion.call(user: admin)
    admin_session = admin.sessions.create!(mfa_verified_at: Time.current)

    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      seller_action(order, "accept", "accept")
      Current.session = admin_session
      @products.first.moderate!(actor: admin, measure: "suspended", category: "prohibited_or_risky",
        reason: "Risk identified", corrections: "Provide details")

      assert_equal "suspended", @products.first.reload.moderation_status
      assert_equal "accepted", order.reload.status
      assert_equal "allocated", order.order_items.sole.stock_reservation.reload.status
      assert_equal BigDecimal("1"), @products.first.inventory.reload.allocated_quantity
      assert Order.occupying_slot.exists?(order.id)
      assert_empty StockMovement.where(movement_type: "release")
      assert_equal %w[submit accept], order.order_events.order(:id).pluck(:action)
    end
  end

  test "a price proposal changes nothing until buyer consent and is applied once with history" do
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      item = order.order_items.sole
      original_rule = item.price_rule
      proposed = seller_action(order, "propose_price_change", "proposal", order_item_id: item.id, new_unit_price_cents: 301)
      proposal = proposed.order_price_proposal
      assert_equal "pending", proposal.status
      assert_equal original_rule, proposal.old_price_rule
      assert_equal 200, item.reload.unit_price_cents
      assert_equal 200, order.reload.total_cents
      assert_equal BigDecimal("1"), @products.first.inventory.reload.reserved_quantity
      assert_raises(OrderWorkflow::InvalidTransition) { seller_action(order, "accept", "premature") }
      assert_raises(OrderWorkflow::InvalidTransition) { seller_action(order, "mark_paid", "premature-payment") }
      assert_equal proposed.id, seller_action(order, "propose_price_change", "proposal",
        order_item_id: item.id, new_unit_price_cents: 301).id

      accepted = buyer_action(order, "accept_price_change", "consent", price_proposal_id: proposal.id)
      assert_equal "accepted", proposal.reload.status
      assert_equal 301, item.reload.unit_price_cents
      assert_equal 301, item.line_total_cents
      assert_equal 301, order.reload.subtotal_cents
      assert_equal 301, order.total_cents
      assert_equal 301, order.summary.fetch("items").sole.fetch("unit_price_cents")
      assert_equal proposal.id, accepted.order_price_proposal_id
      assert_equal accepted.id, buyer_action(order, "accept_price_change", "consent", price_proposal_id: proposal.id).id
      assert_equal 1, order.order_events.where(action: "accept_price_change").count
      assert_equal "reserved", item.stock_reservation.reload.status
      seller_action(order, "accept", "seller-accept")
      assert_equal "allocated", item.stock_reservation.reload.status
    end
  end

  test "fiscal price revisions require and freeze a complete replacement snapshot" do
    ActsAsTenant.with_tenant(@shop) do
      product = @products.first
      product.update!(tax_rate_percent: BigDecimal("5.5"), tax_treatment: "taxable")
      ProductPricing.replace_rules!(product:, actor: @seller, values: {
        "base" => "2.00", "base_basis" => "ht", "base_gross_ht" => "3.00", "base_discount_ht" => "1.00"
      })
      order = create_order
      item = order.order_items.sole
      assert_raises(OrderWorkflow::InvalidOperation) do
        seller_action(order, "propose_price_change", "missing-fiscal-input",
          order_item_id: item.id, new_unit_price_cents: 300)
      end

      attributes = {
        gross_unit_ht_cents: 350, discount_unit_ht_cents: 50, discount_percent: nil
      }
      event = seller_action(order, "propose_price_change", "fiscal-proposal",
        order_item_id: item.id, new_unit_price_cents: 300, new_price_fiscal_attributes: attributes)
      proposal = event.order_price_proposal
      assert_equal event.id, seller_action(order, "propose_price_change", "fiscal-proposal",
        order_item_id: item.id, new_unit_price_cents: 300, new_price_fiscal_attributes: attributes).id
      assert_equal 200, item.reload.unit_price_cents
      assert_equal 300, proposal.new_price_rule.fetch("price_cents")
      assert_equal 350, proposal.new_price_rule.dig("fiscal", "gross_unit_ht_cents")
      assert_equal 50, proposal.new_price_rule.dig("fiscal", "discount_unit_ht_cents")

      buyer_action(order, "accept_price_change", "fiscal-consent", price_proposal_id: proposal.id)
      assert_equal 300, item.reload.unit_price_cents
      assert_equal 350, item.price_rule.dig("fiscal", "gross_unit_ht_cents")
      assert_equal 50, item.price_rule.dig("fiscal", "discount_unit_ht_cents")
      assert_equal item.price_rule, order.reload.summary.fetch("items").sole.fetch("price_rule")
    end
  end

  test "TTC fiscal price revision validates reconstruction and freezes the HT base" do
    ActsAsTenant.with_tenant(@shop) do
      product = @products.first
      product.update!(tax_rate_percent: BigDecimal("5.5"), tax_treatment: "taxable")
      ProductPricing.replace_rules!(product:, actor: @seller, values: {
        "base" => "3.17", "base_basis" => "ttc", "base_gross_ht" => "3.00"
      })
      order = create_order
      item = order.order_items.sole
      assert_raises(OrderWorkflow::InvalidOperation) do
        seller_action(order, "propose_price_change", "ttc-inexact",
          order_item_id: item.id, new_unit_price_cents: 421,
          new_price_fiscal_attributes: { gross_unit_ht_cents: 400, discount_unit_ht_cents: nil,
            discount_percent: nil })
      end

      assert_empty order.order_price_proposals
      proposal = seller_action(order, "propose_price_change", "ttc-proposal",
        order_item_id: item.id, new_unit_price_cents: 422,
        new_price_fiscal_attributes: { gross_unit_ht_cents: 400, discount_unit_ht_cents: nil,
          discount_percent: nil }).order_price_proposal

      assert_equal 300, item.price_rule.dig("fiscal", "gross_unit_ht_cents")
      assert_equal 400, proposal.new_price_rule.dig("fiscal", "gross_unit_ht_cents")
      buyer_action(order, "accept_price_change", "ttc-consent", price_proposal_id: proposal.id)
      assert_equal 422, item.reload.unit_price_cents
      assert_equal 400, item.price_rule.dig("fiscal", "gross_unit_ht_cents")
    end
  end

  test "a price revision cannot introduce a cumulative TTC rounding mismatch" do
    ActsAsTenant.with_tenant(@shop) do
      @products.each do |product|
        product.update!(tax_rate_percent: BigDecimal("20"), tax_treatment: "taxable")
        ProductPricing.replace_rules!(product:, actor: @seller, values: {
          "base" => "0.05", "base_basis" => "ttc", "base_gross_ht" => "0.04"
        })
      end
      order = create_order(two_items: true)
      item = order.order_items.first
      assert_raises(OrderWorkflow::InvalidOperation) do
        seller_action(order, "propose_price_change", "cumulative-rounding",
          order_item_id: item.id, new_unit_price_cents: 4,
          new_price_fiscal_attributes: { gross_unit_ht_cents: 3, discount_unit_ht_cents: nil,
            discount_percent: nil })
      end
      assert_empty order.order_price_proposals
      assert_equal 10, order.reload.total_cents
      assert_equal 5, item.reload.unit_price_cents
    end
  end

  test "refused or voided proposals preserve the original price and cannot be accepted later" do
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      item = order.order_items.sole
      proposal = seller_action(order, "propose_price_change", "proposal",
        order_item_id: item.id, new_unit_price_cents: 300).order_price_proposal
      assert_raises(Pundit::NotAuthorizedError) do
        Current.session = @other_session
        workflow(order, @other, "accept_price_change", "other", price_proposal_id: proposal.id)
      end
      buyer_action(order, "deny_price_change", "deny", price_proposal_id: proposal.id)
      assert_equal "denied", proposal.reload.status
      assert_equal 200, item.reload.unit_price_cents
      assert_equal 200, order.reload.total_cents
      assert_raises(OrderWorkflow::InvalidTransition) { buyer_action(order, "accept_price_change", "late", price_proposal_id: proposal.id) }

      second = seller_action(order, "propose_price_change", "proposal-2",
        order_item_id: item.id, new_unit_price_cents: 350).order_price_proposal
      request = buyer_action(order, "request_cancellation", "request").order_cancellation_request
      assert_raises(OrderWorkflow::InvalidTransition) { buyer_action(order, "accept_price_change", "pending-cancellation", price_proposal_id: second.id) }
      seller_action(order, "accept_cancellation", "cancel", cancellation_request_id: request.id)
      assert_equal "voided", second.reload.status
      assert_equal 200, item.reload.unit_price_cents
      assert_equal "released", item.stock_reservation.reload.status
      assert_raises(OrderWorkflow::InvalidTransition) { buyer_action(order, "accept_price_change", "after-cancellation", price_proposal_id: second.id) }
    end
  end

  test "acceptance revalidates the product without altering the existing reservation" do
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      item = order.order_items.sole
      proposal = seller_action(order, "propose_price_change", "proposal",
        order_item_id: item.id, new_unit_price_cents: 301).order_price_proposal
      @products.first.update!(moderation_status: "suspended")
      assert_raises(OrderWorkflow::InvalidTransition) { buyer_action(order, "accept_price_change", "consent", price_proposal_id: proposal.id) }
      assert_equal "pending", proposal.reload.status
      assert_equal "submitted", order.reload.status
      assert_equal 200, item.reload.unit_price_cents
      assert_equal "reserved", item.stock_reservation.reload.status
      assert_equal BigDecimal("1"), @products.first.inventory.reload.reserved_quantity
      assert_empty order.order_events.where(action: "accept_price_change")
      buyer_action(order, "deny_price_change", "deny", price_proposal_id: proposal.id)
      assert_equal "denied", proposal.reload.status
    end
  end

  test "a price proposal cannot target an item belonging to a different order" do
    ActsAsTenant.with_tenant(@shop) do
      first = create_order
      second = create_order
      other_item = second.order_items.sole
      assert_raises(OrderWorkflow::InvalidOperation) do
        seller_action(first, "propose_price_change", "wrong-item", order_item_id: other_item.id, new_unit_price_cents: 301)
      end
      assert_empty first.order_price_proposals
      assert_equal 200, first.reload.total_cents
      assert_equal 200, second.reload.total_cents
      assert_raises(ActiveRecord::InvalidForeignKey) do
        OrderPriceProposal.transaction(requires_new: true) do
          OrderPriceProposal.create!(shop: @shop, order: first, order_item: other_item,
            old_unit_price_cents: 200, new_unit_price_cents: 301, old_line_total_cents: 200,
            new_line_total_cents: 301, old_price_rule: other_item.price_rule)
        end
      end
    end
  end

  test "an accepted fractional line price uses the approved half-cent rounding" do
    ActsAsTenant.with_tenant(@shop) do
      Current.session = @seller_session
      product = Product.create!(name: "Flour", unit_code: "kg", minimum_quantity: "0.5", quantity_step: "0.5", published: true)
      ProductPricing.replace_rules!(product: product, actor: @seller, values: { "base" => "2.00" })
      ProductInventory.adjust!(product: product, quantity: 2, movement_type: "receipt", reason: "Receipt", actor: @seller)
      @cart.cart_items.create!(product: product, quantity: "0.5")
      Current.session = @buyer_session
      preview = OrderSubmission.prepare!(actor: @buyer, cart_id: @cart.id, slot_id: @slot.id)
      order = OrderSubmission.call(actor: @buyer, accepted_token: preview.fetch(:token))
      item = order.order_items.sole
      proposal = seller_action(order, "propose_price_change", "proposal",
        order_item_id: item.id, new_unit_price_cents: 201).order_price_proposal
      assert_equal 100, proposal.old_line_total_cents
      assert_equal 101, proposal.new_line_total_cents
      buyer_action(order, "accept_price_change", "accept", price_proposal_id: proposal.id)
      assert_equal 101, item.reload.line_total_cents
      assert_equal 101, order.reload.total_cents
    end
  end

  test "all active states and delivered orders continue occupying capacity" do
    ActsAsTenant.with_tenant(@shop) do
      @slot.update!(capacity: 1)
      order = create_order
      other_preview = prepare_other_order
      [ nil, "accept", "prepare", "mark_ready", "deliver" ].each_with_index do |action, index|
        seller_action(order, action, "capacity-#{index}") if action
        Current.session = @other_session
        assert_raises(OrderSubmission::Unavailable) do
          OrderSubmission.call(actor: @other, accepted_token: other_preview.fetch(:token))
        end
      end
      assert_equal "delivered", order.reload.status
      assert_not Order.ongoing.exists?(order.id)
      assert_equal 1, Order.occupying_slot.count
    end
  end

  test "refusal and accepted cancellation free capacity for another submission" do
    ActsAsTenant.with_tenant(@shop) do
      @slot.update!(capacity: 1)
      order = create_order
      other_preview = prepare_other_order
      seller_action(order, "refuse", "refuse", reason_code: "unavailable")
      Current.session = @other_session
      other_order = OrderSubmission.call(actor: @other, accepted_token: other_preview.fetch(:token))
      request = workflow(other_order, @other, "request_cancellation", "request").order_cancellation_request
      seller_action(other_order, "accept_cancellation", "cancel", cancellation_request_id: request.id)
      assert_empty Order.occupying_slot
      assert_empty Order.ongoing
      assert_equal 2, StockMovement.where(movement_type: "release").count
      replacement = create_order
      assert_equal "submitted", replacement.status
    end
  end

  test "each valid refusal reason releases reserved stock and slot once" do
    ActsAsTenant.with_tenant(@shop) do
      OrderWorkflow::REFUSAL_REASONS.each_with_index do |reason_code, index|
        order = create_order
        assert_raises(OrderWorkflow::InvalidOperation) do
          seller_action(order, "refuse", "bad", reason_code: "unknown")
        end
        detail = reason_code == "other" ? "Explanation" : nil
        event = seller_action(order, "refuse", "refuse", reason_code: reason_code, reason: detail)
        assert_equal reason_code, event.reason_code
        detail ? assert_equal(detail, event.reason) : assert_nil(event.reason)
        assert_equal "refused", order.reload.status
        assert_not Order.ongoing.exists?(order.id)
        assert_not Order.occupying_slot.exists?(order.id)
        assert_equal "released", order.order_items.sole.stock_reservation.reload.status
        assert_equal event.id, seller_action(order, "refuse", "refuse", reason_code: reason_code, reason: detail).id
        assert_equal index + 1, StockMovement.where(movement_type: "release").count
      end
      assert_equal BigDecimal("0"), @products.first.inventory.reload.reserved_quantity
    end
  end

  test "pending and denied cancellation preserve stock, acceptance releases allocated stock once" do
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      requested = buyer_action(order, "request_cancellation", "request-1")
      request = requested.order_cancellation_request
      assert_equal "pending", request.status
      assert_equal "submitted", order.reload.status
      assert_equal BigDecimal("1"), @products.first.inventory.reload.reserved_quantity
      travel 3.days do
        assert_equal "pending", request.reload.status
        assert_equal "submitted", order.reload.status
        assert_equal BigDecimal("1"), @products.first.inventory.reload.reserved_quantity
        assert Order.occupying_slot.exists?(order.id)
      end
      assert_raises(OrderWorkflow::InvalidTransition) { buyer_action(order, "request_cancellation", "duplicate") }
      assert_raises(OrderWorkflow::InvalidOperation) do
        seller_action(order, "deny_cancellation", "deny", cancellation_request_id: request.id)
      end
      denied = seller_action(order, "deny_cancellation", "deny", cancellation_request_id: request.id, reason: "Not possible")
      assert_equal "Not possible", denied.reason
      assert_equal "denied", request.reload.status
      assert_equal "submitted", order.reload.status
      assert_equal BigDecimal("1"), @products.first.inventory.reload.reserved_quantity
      seller_action(order, "accept", "accept")
      new_request = buyer_action(order, "request_cancellation", "request-2").order_cancellation_request
      seller_action(order, "prepare", "prepare")
      seller_action(order, "mark_ready", "ready")
      assert_raises(OrderWorkflow::InvalidTransition) { seller_action(order, "deliver", "deliver") }
      accepted = seller_action(order, "accept_cancellation", "cancel", cancellation_request_id: new_request.id)
      assert_equal "accepted", new_request.reload.status
      assert_equal "cancelled", order.reload.status
      assert_not Order.ongoing.exists?(order.id)
      assert_not Order.occupying_slot.exists?(order.id)
      assert_equal BigDecimal("0"), @products.first.inventory.reload.allocated_quantity
      assert_equal "released", order.order_items.sole.stock_reservation.reload.status
      assert_equal accepted.id, seller_action(order, "accept_cancellation", "cancel", cancellation_request_id: new_request.id).id
      assert_equal 1, StockMovement.where(movement_type: "release").count
    end
  end

  test "refusing a submitted order closes an outstanding cancellation without claiming acceptance" do
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      request = buyer_action(order, "request_cancellation", "request").order_cancellation_request
      event = seller_action(order, "refuse", "refuse", reason_code: "unavailable")
      assert_equal request.id, event.order_cancellation_request_id
      assert_equal "closed_by_refusal", request.reload.status
      assert_equal "refused", order.reload.status
      assert_raises(OrderWorkflow::InvalidTransition) do
        seller_action(order, "accept_cancellation", "cancel", cancellation_request_id: request.id)
      end
      assert_equal 1, StockMovement.where(movement_type: "release").count
    end
  end

  test "only the verified owner can request and the seller can decide with a valid session and tenant" do
    order = nil
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      assert_raises(Pundit::NotAuthorizedError) { buyer_action(order, "accept", "wrong-role") }
      Current.session = @other_session
      assert_raises(Pundit::NotAuthorizedError) { workflow(order, @other, "request_cancellation", "other") }
      assert_raises(Pundit::NotAuthorizedError) { workflow(order, @other, "accept", "other-seller") }
      Current.session = @buyer_session
      @buyer.update!(email_verified_at: nil)
      assert_raises(Pundit::NotAuthorizedError) { workflow(order, @buyer, "request_cancellation", "unverified") }
      @buyer.update!(email_verified_at: Time.current)
      Current.session = @seller_session
      @seller_session.destroy!
      assert_raises(Pundit::NotAuthorizedError) { workflow(order, @seller, "accept", "revoked") }
      assert_equal "submitted", order.reload.status
      assert_equal [ "submit" ], order.order_events.pluck(:action)
    end
    Current.session = @buyer_session
    assert_raises(Pundit::NotAuthorizedError) { workflow(order, @buyer, "request_cancellation", "no-tenant") }
  end

  test "other tenants cannot access events, orders or requests and composite keys reject cross order references" do
    other_seller = users(:two)
    other_seller.update!(seller: true)
    application = SellerApplication.create!(user: other_seller, status: "accepted")
    other_shop = Shop.create!(user: other_seller, seller_application: application, name: "Other workflow shop")
    other_session = other_seller.sessions.create!
    order, request = ActsAsTenant.with_tenant(@shop) do
      order = create_order
      [ order, buyer_action(order, "request_cancellation", "request").order_cancellation_request ]
    end
    ActsAsTenant.with_tenant(other_shop) do
      Current.session = other_session
      assert_empty Order.where(id: order.id)
      assert_empty OrderEvent.where(order_id: order.id)
      assert_empty OrderCancellationRequest.where(id: request.id)
      assert_raises(Pundit::NotAuthorizedError) { workflow(order, other_seller, "accept", "cross-shop") }
      assert_raises(ActiveRecord::InvalidForeignKey) do
        OrderEvent.transaction(requires_new: true) do
          OrderEvent.insert_all!([ {
            shop_id: other_shop.id, order_id: order.id, actor_id: other_seller.id, session_id: other_session.id,
            actor_role: "seller", action: "accept", to_status: "accepted", operation: {},
            created_at: Time.current, updated_at: Time.current
          } ])
        end
      end
    end
  end

  test "illegal transitions and idempotency key reuse never alter the order" do
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      assert_raises(OrderWorkflow::InvalidTransition) { seller_action(order, "prepare", "too-soon") }
      assert_raises(OrderWorkflow::InvalidOperation) { seller_action(order, "refuse", "bad-note", reason_code: "unavailable", reason: "detail") }
      assert_raises(ActiveRecord::RecordInvalid) { order.accept! }
      order.reload
      event = seller_action(order, "accept", "key")
      assert_equal event.id, seller_action(order, "accept", "key").id
      assert_raises(OrderWorkflow::InvalidOperation) { seller_action(order, "prepare", "key") }
      assert_raises(OrderWorkflow::InvalidOperation) { buyer_action(order, "request_cancellation", "key") }
      assert_equal "accepted", order.reload.status
      assert_equal 1, StockMovement.where(movement_type: "allocation").count
    end
  end

  test "a failure after one allocation rolls back every stock line and history" do
    ActsAsTenant.with_tenant(@shop) do
      order = create_order(two_items: true)
      second = order.order_items.order(:product_id).last.stock_reservation
      StockReservation.where(id: second.id).update_all(status: "released")
      Order.transaction do
        assert_raises(OrderWorkflow::InconsistentReservation) { seller_action(order, "accept", "accept") }
      end
      assert_equal "submitted", order.reload.status
      assert_equal "reserved", order.order_items.order(:product_id).first.stock_reservation.reload.status
      assert_equal BigDecimal("1"), @products.first.inventory.reload.reserved_quantity
      assert_equal BigDecimal("0"), @products.first.inventory.allocated_quantity
      assert_empty StockMovement.where(movement_type: "allocation")
      assert_equal [ "submit" ], order.order_events.pluck(:action)
    end
  end

  test "acceptance confirms only the accepted terms and an explicit time within the slot" do
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      summary = order.summary.deep_dup
      assert_nil order.confirmed_fulfillment
      assert_nil order.confirmed_fulfillment_at
      terms = summary.slice("point", "slot_id", "slot")
      start_at = Time.iso8601(summary.dig("slot", "starts_at"))
      end_at = Time.iso8601(summary.dig("slot", "ends_at"))

      assert_raises(OrderWorkflow::InvalidOperation) { seller_action(order, "accept", "no-time", final_fulfillment_at: nil) }
      assert_raises(OrderWorkflow::InvalidOperation) { seller_action(order, "accept", "no-terms", final_fulfillment: nil) }
      assert_raises(OrderWorkflow::InvalidOperation) { seller_action(order, "accept", "no-zone", final_fulfillment_at: "2026-01-01T10:00:00") }
      changed = terms.deep_dup
      changed["point"]["location"] = "Another address"
      assert_raises(OrderWorkflow::ConsentRequired) { seller_action(order, "accept", "changed", final_fulfillment: changed) }
      assert_raises(OrderWorkflow::ConsentRequired) do
        seller_action(order, "accept", "extra", final_fulfillment: terms.merge("instructions" => "Other terms"))
      end
      [ start_at - 1.second, end_at ].each do |time|
        assert_raises(OrderWorkflow::ConsentRequired) { seller_action(order, "accept", "out", final_fulfillment_at: time.iso8601(6)) }
      end
      assert_equal "submitted", order.reload.status
      assert_nil order.confirmed_fulfillment_at
      assert_empty StockMovement.where(movement_type: "allocation")

      event = seller_action(order, "accept", "accept", final_fulfillment_at: start_at.getlocal("+02:00").iso8601(6))
      assert_equal start_at, order.reload.confirmed_fulfillment_at
      assert_equal terms, order.confirmed_fulfillment
      assert_equal summary, order.summary
      assert_equal terms, event.operation.fetch("final_fulfillment")
      assert_equal start_at.utc.iso8601(6), event.operation.fetch("final_fulfillment_at")
      assert_equal event.id, seller_action(order, "accept", "accept", final_fulfillment_at: start_at.iso8601(6)).id
      assert_raises(OrderWorkflow::InvalidOperation) do
        seller_action(order, "accept", "accept", final_fulfillment_at: (start_at + 1.second).iso8601(6))
      end
      assert_raises(ActiveRecord::RecordNotSaved) { order.update!(confirmed_fulfillment_at: start_at + 1.minute) }
      assert_equal start_at, order.reload.confirmed_fulfillment_at
    end
  end

  test "payment tracking is seller only, replay safe and creates immutable audit without stock movements" do
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      assert_equal "pending", order.payment_status
      assert_raises(Pundit::NotAuthorizedError) { buyer_action(order, "mark_paid", "buyer") }
      Current.session = @other_session
      assert_raises(Pundit::NotAuthorizedError) { workflow(order, @other, "mark_paid", "other") }
      assert_raises(OrderWorkflow::InvalidTransition) { seller_action(order, "correct_payment", "wrong", reason: "Error") }
      paid = seller_action(order, "mark_paid", "paid")
      assert_equal "paid", order.reload.payment_status
      assert_equal "submitted", paid.from_status
      assert_equal "submitted", paid.to_status
      assert_equal "pending", paid.operation.fetch("from_payment_status")
      assert_equal "paid", paid.operation.fetch("to_payment_status")
      assert_equal @seller.id, paid.actor_id
      assert_equal @seller_session.id, paid.session_id
      assert paid.created_at
      assert_equal paid.id, seller_action(order, "mark_paid", "paid").id
      assert_raises(OrderWorkflow::InvalidTransition) { seller_action(order, "mark_paid", "duplicate") }
      assert_raises(OrderWorkflow::InvalidOperation) { seller_action(order, "correct_payment", "missing") }
      assert_raises(OrderWorkflow::InvalidOperation) { seller_action(order, "correct_payment", "blank", reason: "  ") }
      corrected = seller_action(order, "correct_payment", "correct", reason: "Mistaken entry")
      assert_equal "pending", order.reload.payment_status
      assert_equal "Mistaken entry", corrected.reason
      assert_equal "paid", corrected.operation.fetch("from_payment_status")
      assert_equal "pending", corrected.operation.fetch("to_payment_status")
      assert_equal corrected.id, seller_action(order, "correct_payment", "correct", reason: "Mistaken entry").id
      assert_raises(OrderWorkflow::InvalidOperation) { seller_action(order, "correct_payment", "correct", reason: "Different") }
      assert_raises(ActiveRecord::RecordNotSaved) { corrected.update!(reason: "changed") }
      assert_raises(ActiveRecord::RecordNotSaved) { order.update!(payment_status: "paid") }
      assert_equal "pending", order.reload.payment_status
      assert_equal "reserved", order.order_items.sole.stock_reservation.reload.status
      assert_equal BigDecimal("1"), @products.first.inventory.reload.reserved_quantity
      assert Order.occupying_slot.exists?(order.id)
      assert_empty StockMovement.where(movement_type: %w[release allocation fulfillment])
    end
  end

  test "legacy accepted orders remain actionable without inventing confirmed terms" do
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      seller_action(order, "accept", "accept")
      Order.where(id: order.id).update_all(fulfillment_confirmation_required: false,
        confirmed_fulfillment: nil, confirmed_fulfillment_at: nil)
      seller_action(order.reload, "mark_paid", "paid")
      seller_action(order, "prepare", "prepare")
      assert_equal "preparing", order.reload.status
      assert_equal "paid", order.payment_status
      assert_nil order.confirmed_fulfillment
      assert_nil order.confirmed_fulfillment_at
      assert_equal "allocated", order.order_items.sole.stock_reservation.reload.status
    end
  end

  test "fulfillment consent transfers a place once without touching stock prices or original terms" do
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      seller_action(order, "accept", "accept")
      seller_action(order, "mark_paid", "paid")
      original = order.reload.summary.deep_dup
      target = fulfillment_target
      movements = StockMovement.count
      assert_equal @slot.id, order.reload.fulfillment_slot_id
      @other.update!(seller: true)
      other_shop = @other.create_shop!(seller_application: SellerApplication.create!(user: @other, status: "accepted"), name: "Other")
      other_slot = ActsAsTenant.with_tenant(other_shop) do
        point = FulfillmentPoint.create!(name: "Private other point", mode: "pickup", location: "Private address")
        point.fulfillment_slots.create!(shop: other_shop, starts_at: @slot.starts_at,
          ends_at: @slot.ends_at, closes_at: @slot.closes_at, capacity: 1)
      end
      assert_raises(OrderWorkflow::InvalidOperation) do
        seller_action(order, "propose_fulfillment_change", "cross-shop", target_slot_id: other_slot.id,
          final_fulfillment_at: other_slot.starts_at.iso8601(6), reason: "Change")
      end
      assert_empty FulfillmentSlot.where(id: other_slot.id)
      proposal = propose_fulfillment(order, target)
      assert_equal original.slice("point", "slot_id", "slot"), order.confirmed_fulfillment
      assert_equal "pending", proposal.status
      assert_equal 0, Order.occupying_slot.where(fulfillment_slot_id: target.id).count

      consent = buyer_action(order, "accept_fulfillment_change", "consent", fulfillment_proposal_id: proposal.id)
      assert_equal target.id, order.reload.fulfillment_slot_id
      assert_equal target.starts_at, order.confirmed_fulfillment_at
      assert_equal "delivery", order.effective_fulfillment.dig("point", "mode")
      assert_equal original, order.summary
      assert_equal 200, order.total_cents
      assert_equal 0, order.fee_cents
      assert_equal "paid", order.payment_status
      assert_equal movements, StockMovement.count
      assert_equal "allocated", order.order_items.sole.stock_reservation.reload.status
      assert_equal 1, order.fulfillment_revision
      assert_equal "accepted", proposal.reload.status
      assert proposal.resolved_at
      assert_equal consent.id, buyer_action(order, "accept_fulfillment_change", "consent", fulfillment_proposal_id: proposal.id).id
      assert_equal 1, order.reload.fulfillment_revision
      assert_equal 0, Order.occupying_slot.where(fulfillment_slot_id: @slot.id).count
      assert_equal 1, Order.occupying_slot.where(fulfillment_slot_id: target.id).count
      assert_raises(ActiveRecord::RecordNotSaved) { proposal.update!(reason: "Replacement") }
      seller_action(order, "prepare", "prepare")
      assert_raises(OrderWorkflow::InvalidTransition) { seller_action(order, "mark_ready", "wrong-mode") }
      seller_action(order, "dispatch", "dispatch")

      OrderNotificationRecorder.call(event: consent)
      assert_equal [ @buyer.id, @seller.id ].sort, OrderNotification.where(order_event: consent).pluck(:recipient_id).sort
      assert OrderNotification.where(order_event: consent).all? { |notification| notification.message.include?("Target") }
    end
  end

  test "fulfillment silence refusal withdrawal and incident contact preserve the initial place" do
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      seller_action(order, "accept", "accept")
      terms = order.reload.effective_fulfillment.deep_dup
      target = fulfillment_target
      proposal = propose_fulfillment(order, target)
      travel 1.hour do
        assert_equal terms, order.reload.effective_fulfillment
        assert_equal @slot.id, order.fulfillment_slot_id
      end
      buyer_action(order, "deny_fulfillment_change", "deny-remise", fulfillment_proposal_id: proposal.id)
      assert_equal "denied", proposal.reload.status
      assert_raises(OrderWorkflow::InvalidTransition) do
        buyer_action(order, "accept_fulfillment_change", "late", fulfillment_proposal_id: proposal.id)
      end
      second = propose_fulfillment(order, target, key: "second")
      seller_action(order, "withdraw_fulfillment_change", "withdraw", fulfillment_proposal_id: second.id)
      assert_equal "withdrawn", second.reload.status
      event = seller_action(order, "report_fulfillment_incident", "incident", reason: "Please contact the farm to agree on a solution")
      OrderNotificationRecorder.call(event: event)
      notification = OrderNotification.find_by!(order_event: event)
      assert_equal @buyer.id, notification.recipient_id
      assert_includes notification.message, "Please contact the farm"
      assert_equal terms, order.reload.effective_fulfillment
      assert_equal @slot.id, order.fulfillment_slot_id
      assert_equal "accepted", order.status
      assert_equal "allocated", order.order_items.sole.stock_reservation.reload.status
      assert_equal event.id, seller_action(order, "report_fulfillment_incident", "incident",
        reason: "Please contact the farm to agree on a solution").id
    end
  end

  test "fulfillment target times use inclusive start exclusive end and reject stale proposals" do
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      seller_action(order, "accept", "accept")
      target = fulfillment_target
      [ target.starts_at - Rational(1, 1_000_000), target.ends_at ].each do |time|
        assert_raises(OrderWorkflow::InvalidOperation) do
          propose_fulfillment(order, target, time: time)
        end
      end
      proposal = propose_fulfillment(order, target)
      Order.where(id: order.id).update_all(fulfillment_revision: 1)
      assert_raises(OrderWorkflow::InvalidTransition) do
        buyer_action(order, "accept_fulfillment_change", "stale", fulfillment_proposal_id: proposal.id)
      end
      assert_equal @slot.id, order.reload.fulfillment_slot_id
      assert_equal "pending", proposal.reload.status
      Order.where(id: order.id).update_all(fulfillment_revision: 0)
      target.update!(ends_at: target.ends_at + 1.hour)
      assert_raises(OrderWorkflow::InvalidTransition) do
        buyer_action(order, "accept_fulfillment_change", "changed-target", fulfillment_proposal_id: proposal.id)
      end
      assert_equal @slot.id, order.reload.fulfillment_slot_id
    end
  end

  test "fulfillment acceptance revalidates closure activation capacity and cancellation" do
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      seller_action(order, "accept", "accept")
      target = fulfillment_target
      proposal = propose_fulfillment(order, target)
      target.update!(active: false)
      assert_raises(OrderWorkflow::InvalidTransition) do
        buyer_action(order, "accept_fulfillment_change", "inactive", fulfillment_proposal_id: proposal.id)
      end
      target.update!(active: true)
      travel_to target.closes_at, with_usec: true do
        assert_raises(OrderWorkflow::InvalidTransition) do
          buyer_action(order, "accept_fulfillment_change", "closed", fulfillment_proposal_id: proposal.id)
        end
      end
      target.update!(anonymized_occupancy_count: target.capacity)
      assert_raises(OrderWorkflow::InvalidTransition) do
        buyer_action(order, "accept_fulfillment_change", "full", fulfillment_proposal_id: proposal.id)
      end
      target.update!(anonymized_occupancy_count: 0)
      request = buyer_action(order, "request_cancellation", "cancel-request").order_cancellation_request
      assert_raises(OrderWorkflow::InvalidTransition) do
        buyer_action(order, "accept_fulfillment_change", "cancelling", fulfillment_proposal_id: proposal.id)
      end
      seller_action(order, "accept_cancellation", "cancel", cancellation_request_id: request.id)
      assert_equal "voided", proposal.reload.status
      assert_equal @slot.id, order.reload.fulfillment_slot_id
      assert_equal "released", order.order_items.sole.stock_reservation.reload.status
    end
  end

  test "changing only final time in a full closed slot does not consume another place" do
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      seller_action(order, "accept", "accept")
      @slot.update!(capacity: 1, closes_at: 1.minute.ago, active: false)
      proposal = propose_fulfillment(order, @slot, time: @slot.starts_at + 1.minute)
      buyer_action(order, "accept_fulfillment_change", "same-slot", fulfillment_proposal_id: proposal.id)
      assert_equal @slot.starts_at + 1.minute, order.reload.confirmed_fulfillment_at
      assert_equal 1, Order.occupying_slot.where(fulfillment_slot_id: @slot.id).count
    end
  end

  test "committed configuration is preserved and capacity cannot fall below occupancy" do
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      assert_not @point.update(location: "New location")
      assert_not @slot.update(starts_at: @slot.starts_at + 1.minute)
      @slot.reload.update!(capacity: 2)
      @slot.update!(anonymized_occupancy_count: 1)
      assert_not @slot.update(capacity: 1)
      @slot.reload.update!(anonymized_occupancy_count: 0)
      @slot.update!(active: false)
      @point.reload.update!(active: false, fee_cents: 90)
      assert_equal "Farm", order.reload.summary.dig("point", "location")
      assert_equal 0, order.fee_cents
      assert_includes FulfillmentConfigurationEvent.where(record_type: "FulfillmentPoint", record_id: @point.id).last.changed_fields, "active"
    end
  end

  test "fulfillment decisions reject other buyers and other shop targets" do
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      seller_action(order, "accept", "accept")
      proposal = propose_fulfillment(order, fulfillment_target)
      Current.session = @other_session
      assert_raises(Pundit::NotAuthorizedError) do
        workflow(order, @other, "accept_fulfillment_change", "other", fulfillment_proposal_id: proposal.id)
      end
      assert_raises(OrderWorkflow::InvalidOperation) do
        seller_action(order, "propose_fulfillment_change", "invalid-slot",
          target_slot_id: -1, final_fulfillment_at: @slot.starts_at.iso8601(6), reason: "Change")
      end
      assert_equal "pending", proposal.reload.status
    end
  end

  test "ready pickup becomes preparing only on consent and must be dispatched before delivery" do
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      seller_action(order, "accept", "accept")
      seller_action(order, "prepare", "prepare")
      seller_action(order, "mark_ready", "ready")
      seller_action(order, "mark_paid", "paid")
      original = order.reload.attributes.slice("summary", "fee_cents", "total_cents", "payment_status")
      inventory = @products.first.inventory.reload.attributes
      movements = StockMovement.count
      target = fulfillment_target
      proposal = propose_fulfillment(order, target)
      assert_equal "ready", order.reload.status
      assert_equal @slot.id, order.fulfillment_slot_id
      assert_equal "pickup", order.effective_fulfillment.dig("point", "mode")
      assert_raises(AASM::InvalidTransition) { order.resume_for_delivery! }

      consent = buyer_action(order, "accept_fulfillment_change", "consent", fulfillment_proposal_id: proposal.id)
      assert_equal "ready", consent.from_status
      assert_equal "preparing", consent.to_status
      assert_equal "preparing", order.reload.status
      assert_equal target.id, order.fulfillment_slot_id
      assert_equal original, order.attributes.slice(*original.keys)
      assert_equal inventory, @products.first.inventory.reload.attributes
      assert_equal movements, StockMovement.count
      assert_equal consent.id, buyer_action(order, "accept_fulfillment_change", "consent", fulfillment_proposal_id: proposal.id).id
      assert_raises(OrderWorkflow::InvalidTransition) { seller_action(order, "deliver", "without-dispatch") }
      assert_raises(OrderWorkflow::InvalidTransition) { seller_action(order, "mark_ready", "pickup-again") }
      seller_action(order, "dispatch", "dispatch")
      seller_action(order, "deliver", "deliver")
      assert_equal "delivered", order.reload.status
      assert_equal %w[submit accept prepare mark_ready mark_paid propose_fulfillment_change accept_fulfillment_change dispatch deliver],
        order.order_events.order(:id).pluck(:action)
    end
  end

  test "ready pickup rejection or unavailable target never resets preparation or releases the original place" do
    ActsAsTenant.with_tenant(@shop) do
      order = create_order
      seller_action(order, "accept", "accept")
      seller_action(order, "prepare", "prepare")
      seller_action(order, "mark_ready", "ready")
      target = fulfillment_target
      proposal = propose_fulfillment(order, target)
      buyer_action(order, "deny_fulfillment_change", "deny", fulfillment_proposal_id: proposal.id)
      assert_equal "ready", order.reload.status
      assert_equal @slot.id, order.fulfillment_slot_id
      second = propose_fulfillment(order, target, key: "second")
      target.update!(anonymized_occupancy_count: 1)
      assert_raises(OrderWorkflow::InvalidTransition) do
        buyer_action(order, "accept_fulfillment_change", "full", fulfillment_proposal_id: second.id)
      end
      assert_equal "ready", order.reload.status
      assert_equal @slot.id, order.fulfillment_slot_id
      assert_equal 0, order.fulfillment_revision
      assert_equal "pending", second.reload.status
      assert_empty order.order_events.where(action: "accept_fulfillment_change")
      assert_equal "allocated", order.order_items.sole.stock_reservation.reload.status
      target.update!(anonymized_occupancy_count: 0)
      OrderFulfillmentProposal.where(id: second.id).update_all(reason: "")
      assert_raises(ActiveRecord::RecordInvalid) do
        buyer_action(order, "accept_fulfillment_change", "invalid-resolution", fulfillment_proposal_id: second.id)
      end
      assert_equal "ready", order.reload.status
      assert_equal @slot.id, order.fulfillment_slot_id
      assert_equal 0, order.fulfillment_revision
      assert_equal "pending", second.reload.status
      assert_equal 0, Order.occupying_slot.where(fulfillment_slot_id: target.id).count
      assert_empty order.order_events.where(action: "accept_fulfillment_change")
    end
  end

  test "delivery to pickup before dispatch preserves preparation but after dispatch remains unsupported" do
    ActsAsTenant.with_tenant(@shop) do
      @point.update!(mode: "delivery")
      order = create_order
      seller_action(order, "accept", "accept")
      seller_action(order, "prepare", "prepare")
      pickup_point = FulfillmentPoint.create!(name: "Pickup", mode: "pickup", location: "Pickup address")
      pickup = pickup_point.fulfillment_slots.create!(shop: @shop, starts_at: @slot.starts_at,
        ends_at: @slot.ends_at, closes_at: @slot.closes_at, capacity: 1)
      proposal = propose_fulfillment(order, pickup)
      seller_action(order, "dispatch", "dispatch")
      assert_raises(OrderFulfillmentChange::ModeChangeAfterDispatch) do
        buyer_action(order, "accept_fulfillment_change", "after-dispatch", fulfillment_proposal_id: proposal.id)
      end
      assert_equal "in_delivery", order.reload.status
      assert_equal @slot.id, order.fulfillment_slot_id
      seller_action(order, "withdraw_fulfillment_change", "withdraw", fulfillment_proposal_id: proposal.id)
      assert_raises(OrderFulfillmentChange::ModeChangeAfterDispatch) { propose_fulfillment(order, pickup, key: "too-late") }

      other_order = create_order
      seller_action(other_order, "accept", "accept")
      seller_action(other_order, "prepare", "prepare")
      inverse = propose_fulfillment(other_order, pickup)
      buyer_action(other_order, "accept_fulfillment_change", "inverse", fulfillment_proposal_id: inverse.id)
      assert_equal "preparing", other_order.reload.status
      assert_equal "pickup", other_order.effective_fulfillment.dig("point", "mode")
      assert_raises(OrderWorkflow::InvalidTransition) { seller_action(other_order, "dispatch", "wrong") }
      seller_action(other_order, "mark_ready", "ready")
      assert_equal "ready", other_order.reload.status
    end
  end

  test "a same-mode proposal made before dispatch can still be accepted without reversing dispatch" do
    ActsAsTenant.with_tenant(@shop) do
      @point.update!(mode: "delivery")
      order = create_order
      seller_action(order, "accept", "accept")
      seller_action(order, "prepare", "prepare")
      target = fulfillment_target
      proposal = propose_fulfillment(order, target)
      seller_action(order, "dispatch", "dispatch")
      consent = buyer_action(order, "accept_fulfillment_change", "after-dispatch", fulfillment_proposal_id: proposal.id)
      assert_equal "in_delivery", order.reload.status
      assert_equal target.id, order.fulfillment_slot_id
      assert_equal %w[in_delivery in_delivery], [ consent.from_status, consent.to_status ]
      assert_equal "allocated", order.order_items.sole.stock_reservation.reload.status
    end
  end

  private
    def fulfillment_target
      point = FulfillmentPoint.create!(name: "Target", location: "Target address", mode: "delivery", fee_cents: 999,
        instructions: "Ring the bell")
      point.fulfillment_slots.create!(shop: @shop, starts_at: @slot.starts_at + 1.day,
        ends_at: @slot.ends_at + 1.day, closes_at: @slot.closes_at, capacity: 1)
    end

    def propose_fulfillment(order, target, key: "remise-proposal", time: target.starts_at)
      seller_action(order, "propose_fulfillment_change", key, target_slot_id: target.id,
        final_fulfillment_at: time.iso8601(6), reason: "Road closed").order_fulfillment_proposal
    end

    def create_order(two_items: false)
      Current.session = @buyer_session
      @cart.cart_items.create!(product: @products.first, quantity: 1)
      @cart.cart_items.create!(product: @products.last, quantity: 1) if two_items
      preview = OrderSubmission.prepare!(actor: @buyer, cart_id: @cart.id, slot_id: @slot.id)
      OrderSubmission.call(actor: @buyer, accepted_token: preview.fetch(:token))
    end

    def seller_action(order, action, key, **options)
      Current.session = @seller_session
      workflow(order, @seller, action, key, **options)
    end

    def prepare_other_order
      Current.session = @other_session
      cart = Cart.create!(user: @other)
      cart.cart_items.create!(product: @products.first, quantity: 1)
      OrderSubmission.prepare!(actor: @other, cart_id: cart.id, slot_id: @slot.id)
    end

    def buyer_action(order, action, key, **options)
      Current.session = @buyer_session
      workflow(order, @buyer, action, key, **options)
    end

    def workflow(order, actor, action, key, **options)
      if action == "accept"
        options[:final_fulfillment_at] = order.summary.fetch("slot").fetch("starts_at") unless options.key?(:final_fulfillment_at)
        options[:final_fulfillment] = order.summary.slice("point", "slot_id", "slot") unless options.key?(:final_fulfillment)
      end
      OrderWorkflow.call(order_id: order.id, actor: actor, action: action, idempotency_key: key, **options)
    end
end
