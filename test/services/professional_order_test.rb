require "test_helper"
require_relative "../test_helpers/professional_scenario_helper"

class ProfessionalOrderTest < ActiveSupport::TestCase
  include ProfessionalScenarioHelper

  setup { build_professional_scenario }
  teardown { Current.reset }

  test "a contact function alone grants no permission and existing individual orders remain individual" do
    ActsAsTenant.with_tenant(@shop) do
      Current.session = @buyer_session
      preview = OrderSubmission.prepare!(actor: @buyer, cart_id: @cart.id, slot_id: @slot.id)
      individual = OrderSubmission.call(actor: @buyer, accepted_token: preview.fetch(:token))
      original = individual.summary.deep_dup
      @access.update!(revoked_at: Time.current)
      @cart.cart_items.create!(product: @product, quantity: 1)
      assert_raises(OrderSubmission::Unavailable) { choose_professional_context }
      assert_nil @cart.reload.professional_customer_id
      assert_nil individual.reload.professional_customer_id
      assert_equal original, individual.summary
      assert_equal 450, individual.total_cents
      assert_not individual.summary.key?("professional")
      deliver_professional_order(individual)
      assert_nil individual.reload.delivery_note
    end
  end

  test "professional prices and selected recipients are frozen and delivery uses historical amounts" do
    ActsAsTenant.with_tenant(@shop) do
      order = submit_professional_order
      assert_equal 352, order.total_cents
      assert_equal 151, order.order_items.sole.unit_price_cents
      assert_equal @customer.id, order.professional_customer_id
      snapshot = order.summary.fetch("professional").deep_dup
      assert_equal @contact.id, snapshot.dig("recipients", "delivery", "id")
      @contact.update!(name: "Contact remplacé", email_address: "replacement@example.com", archived_at: Time.current)
      @customer.update!(name: "Nouvelle raison sociale", payment_terms: "Conditions nouvelles")
      @product.update!(name: "Nouveau nom")
      @product.price_rules.create!(shop: @shop, created_by: @seller, customer_type: "group", price_cents: 999)
      delivered = deliver_professional_order(order)
      note = order.reload.delivery_note
      assert_equal snapshot, order.summary.fetch("professional")
      assert_equal snapshot, note.snapshot.fetch("professional")
      assert_equal order.confirmed_fulfillment_at.iso8601(6), note.snapshot.fetch("fulfillment_at")
      assert_equal 352, note.snapshot.fetch("total_cents")
      assert_equal "Pommes", note.snapshot.fetch("items").sole.fetch("product_name")
      assert_equal "2.0", note.snapshot.fetch("items").sole.fetch("quantity")
      assert_equal note.order_event_id, delivered.id
      assert_equal "deliver", note.order_event.action
      assert_equal note.id, DeliveryNote.capture!(note.order_event).id
      assert_no_difference "DeliveryNote.count" do
        OrderWorkflow.call(order_id: order.id, actor: @seller, action: "deliver", idempotency_key: "deliver")
      end
      assert_raises(ActiveRecord::RecordNotSaved) { note.update!(snapshot: { "changed" => true }) }
    end
  end

  test "revocation archive and contact changes are revalidated before stock or order creation" do
    ActsAsTenant.with_tenant(@shop) do
      choose_professional_context
      preview = OrderSubmission.prepare!(actor: @buyer, cart_id: @cart.id, slot_id: @slot.id)
      @access.update!(can_order: false, can_view_deliveries: true, can_view_invoice_drafts: true)
      assert_raises(OrderSubmission::Unavailable) { OrderSubmission.call(actor: @buyer, accepted_token: preview.fetch(:token)) }
      @access.update!(can_order: true)
      @contact.update!(name: "Autre destinataire")
      assert_raises(OrderSubmission::Changed) { OrderSubmission.call(actor: @buyer, accepted_token: preview.fetch(:token)) }
      @contact.update!(archived_at: Time.current)
      assert_raises(OrderSubmission::Unavailable) { OrderSubmission.call(actor: @buyer, accepted_token: preview.fetch(:token)) }
      @contact.update!(archived_at: nil)
      @customer.update!(archived_at: Time.current)
      assert_raises(OrderSubmission::Unavailable) { OrderSubmission.call(actor: @buyer, accepted_token: preview.fetch(:token)) }
      assert_empty Order.all
      assert_empty StockReservation.all
      assert_equal BigDecimal("0"), @product.inventory.reload.reserved_quantity
    end
  end

  test "recipient and customer tenant mismatches cannot enter the cart" do
    ActsAsTenant.with_tenant(@shop) do
      another = ProfessionalCustomer.create!(name: "Other organisation")
      contact = another.professional_contacts.create!(shop: @shop, name: "Other person",
        email_address: "other@example.com", functions: %w[delivery])
      Current.session = @buyer_session
      assert_raises(OrderSubmission::Unavailable) do
        ProfessionalCartContext.update!(cart: @cart, actor: @buyer, customer_id: @customer.id,
          contacts: { delivery_contact_id: contact.id })
      end
      @contact.update!(functions: %w[billing])
      assert_raises(OrderSubmission::Unavailable) { choose_professional_context }
      assert_nil @cart.reload.professional_customer_id
      assert_raises(ActiveRecord::InvalidForeignKey) do
        Cart.transaction(requires_new: true) do
          @cart.update_columns(professional_customer_id: @customer.id, delivery_contact_id: contact.id)
        end
      end
    end
  end

  test "delivery and stock changes roll back when the note cannot be recorded" do
    ActsAsTenant.with_tenant(@shop) do
      order = submit_professional_order
      Current.session = @seller_session
      OrderWorkflow.call(order_id: order.id, actor: @seller, action: "accept", idempotency_key: "accept",
        final_fulfillment: order.summary.slice("point", "slot_id", "slot"), final_fulfillment_at: @slot.starts_at.iso8601(6))
      %w[prepare mark_ready].each { |action| OrderWorkflow.call(order_id: order.id, actor: @seller, action: action, idempotency_key: action) }
      fail_creation = -> { throw :abort }
      DeliveryNote.set_callback(:create, :before, fail_creation)
      begin
        assert_raises(ActiveRecord::RecordNotSaved) do
          OrderWorkflow.call(order_id: order.id, actor: @seller, action: "deliver", idempotency_key: "deliver")
        end
      ensure
        DeliveryNote.skip_callback(:create, :before, fail_creation)
      end
      assert_equal "ready", order.reload.status
      assert_equal "allocated", order.order_items.sole.stock_reservation.status
      assert_equal 20, @product.inventory.reload.on_hand_quantity
      assert_empty order.order_events.where(action: "deliver")
      assert_empty DeliveryNote.all
    end
  end

  test "operational document snapshots follow order retention and dispute suspension" do
    ActsAsTenant.with_tenant(@shop) do
      order = submit_professional_order
      deliver_professional_order(order)
      event = order.order_events.find_by!(action: "deliver")
      hold = RetentionHold.create!(record_type: "Order", record_id: order.id, placed_by: @seller, placed_at: Time.current, reason: "Litige")
      cutoff = event.created_at + 60.months
      RetentionPurge.new(cutoff - Rational(1, 1_000_000)).orders(nil)
      assert_nil order.delivery_note.reload.anonymized_at
      RetentionPurge.new(cutoff).orders(nil)
      assert_nil order.delivery_note.reload.anonymized_at
      hold.update!(released_at: cutoff)
      RetentionPurge.new(cutoff).orders(nil)
      note = order.delivery_note.reload
      assert_equal cutoff, note.anonymized_at
      assert_nil note.professional_customer_id
      assert_not note.snapshot.key?("professional")
      assert_not note.snapshot.key?("fulfillment")
      assert_not note.snapshot.key?("fulfillment_at")
      assert_not order.reload.summary.key?("professional")
      assert_nil order.professional_customer_id
      assert_equal 352, note.snapshot.fetch("total_cents")
      assert_equal "Destinataire initial", @contact.reload.name
      assert @customer.reload.persisted?
    end
  end
end
