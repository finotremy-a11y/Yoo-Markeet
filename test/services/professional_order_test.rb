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

  test "delivery note freezes fiscal price and discount metadata from the order" do
    ActsAsTenant.with_tenant(@shop) do
      @product.update!(tax_rate_percent: BigDecimal("5.5"), tax_treatment: "taxable")
      ProductPricing.replace_rules!(product: @product, actor: @seller, values: {
        "base" => "2.00", "base_basis" => "ht", "base_gross_ht" => "2.00",
        "professional" => "1.51", "professional_basis" => "ht", "professional_gross_ht" => "2.00",
        "professional_discount_ht" => "0.49"
      })
      @slot.fulfillment_point.update!(fee_price_basis: "ht")
      order = submit_professional_order
      line = order.order_items.sole
      fiscal = line.price_rule.fetch("fiscal")
      deliver_professional_order(order)

      note_snapshot = order.reload.delivery_note.snapshot
      item_snapshot = note_snapshot.fetch("items").sole
      assert_equal "ht", item_snapshot.fetch("price_basis")
      assert_equal BigDecimal("5.5"), BigDecimal(item_snapshot.fetch("tax_rate_percent"))
      assert_equal fiscal, item_snapshot.fetch("price_rule").fetch("fiscal")
      assert_equal 200, fiscal.fetch("gross_unit_ht_cents")
      assert_equal 49, fiscal.fetch("discount_unit_ht_cents")
      assert_equal "ht", note_snapshot.fetch("fee_price_basis")
    end
  end

  test "fiscal report builds a delivery-note row from frozen values and rejects expurgated sources" do
    ActsAsTenant.with_tenant(@shop) do
      @product.update!(tax_rate_percent: BigDecimal("5.5"), tax_treatment: "taxable")
      ProductPricing.replace_rules!(product: @product, actor: @seller, values: {
        "base" => "2.00", "base_basis" => "ht", "base_gross_ht" => "2.00",
        "professional" => "1.51", "professional_basis" => "ht", "professional_gross_ht" => "2.00",
        "professional_discount_ht" => "0.49"
      })
      @slot.fulfillment_point.update!(fee_price_basis: "ht")
      order = submit_professional_order
      deliver_professional_order(order)
      note = order.reload.delivery_note

      @buyer.webauthn_credentials.create!(credential_id: "fiscal-report-admin-credential",
        public_key: "public-key", name: "Ordinateur")
      MfaRecoveryCode.generate_for!(user: @buyer)
      PlatformAdminPromotion.call(user: @buyer)
      Current.session = @buyer.sessions.create!(mfa_verified_at: Time.current)
      assert_no_difference "PlatformAdminAccessLog.count" do
        error = assert_raises(FiscalAccountingReport::Invalid) do
          FiscalAccountingReport.authorized_call(actor: @buyer, records: [ note ],
            reason: "Autorisation comptable FORM-2026-12")
        end
        assert_equal :formal_authorization_required, error.code
      end
      result = FiscalAccountingReport.send(:from_records, records: [ note ])
      row = CSV.parse(result.documents_csv, col_sep: ";").second
      assert_equal "bon_livraison", row[2]
      assert_equal "0,98", row[16]
      assert_equal "0,50", row[17]
      assert_equal "3,52", row[18]
      assert_equal "0,19", row[19]
      assert_equal "3,71", row[20]
      assert_equal note.order_id.to_s, CSV.parse(result.sources_csv, col_sep: ";").second[5].delete_prefix("'")

      altered = note.snapshot.deep_dup
      altered["total_cents"] += 1
      note.snapshot = altered
      error = assert_raises(FiscalAccountingReport::Mismatch) do
        FiscalAccountingReport.send(:from_records, records: [ note ])
      end
      assert_equal [ "total_cents", 352, 353, 1 ], [ error.field, error.expected, error.actual, error.difference ]
      note.reload

      RetentionPurge.new(note.delivered_at + 60.months).orders(nil)
      error = assert_raises(FiscalAccountingReport::Invalid) do
        FiscalAccountingReport.send(:from_records, records: [ note.reload ])
      end
      assert_equal :expurgated_source, error.code
    end
  end

  test "fiscal preparation report reconciles each frozen delivery source and marks replaced versions" do
    ActsAsTenant.with_tenant(@shop) do
      @product.update!(tax_rate_percent: BigDecimal("5.5"), tax_treatment: "taxable")
      ProductPricing.replace_rules!(product: @product, actor: @seller, values: {
        "base" => "2.00", "base_basis" => "ht", "base_gross_ht" => "2.00",
        "professional" => "1.51", "professional_basis" => "ht", "professional_gross_ht" => "2.00",
        "professional_discount_ht" => "0.49"
      })
      @slot.fulfillment_point.update!(fee_price_basis: "ht")
      order = submit_professional_order
      deliver_professional_order(order)
      note = order.reload.delivery_note
      Current.session = @seller_session
      draft = InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id,
        month: note.delivered_at.in_time_zone("Paris").strftime("%Y-%m"), note_ids: [ note.id ], key: "fiscal")
      first = InvoiceDraftWorkflow.generate!(actor: @seller, draft_id: draft.id, key: "first-fiscal")
      second = InvoiceDraftWorkflow.generate!(actor: @seller, draft_id: draft.id, key: "second-fiscal")

      result = FiscalAccountingReport.send(:from_records, records: [ first, second ])
      rows = CSV.parse(result.documents_csv, col_sep: ";")
      assert_equal({ "1" => "replaced", "2" => "generated" },
        rows.drop(1).to_h { |row| [ row[5], row[6] ] })
      assert_equal 2, rows.length - 1
      assert_equal [ "3,52", "3,52" ], rows.drop(1).map { |row| row[18] }
      assert_equal "bon_livraison", CSV.parse(result.sources_csv, col_sep: ";").second[4]

      InvoiceDraftWorkflow.abandon!(actor: @seller, draft_id: draft.id)
      error = assert_raises(FiscalAccountingReport::Invalid) do
        FiscalAccountingReport.send(:from_records, records: [ first ])
      end
      assert_equal :abandoned_preparation, error.code
    end
  end

  test "fiscal preparation refuses a cumulative tax rounding difference between delivery notes" do
    ActsAsTenant.with_tenant(@shop) do
      @product.update!(tax_rate_percent: BigDecimal("5.5"), tax_treatment: "taxable")
      ProductPricing.replace_rules!(product: @product, actor: @seller, values: {
        "base" => "0.10", "base_basis" => "ht", "base_gross_ht" => "0.10",
        "professional" => "0.10", "professional_basis" => "ht", "professional_gross_ht" => "0.10"
      })
      @slot.fulfillment_point.update!(fee_cents: 0)
      @cart.cart_items.sole.update!(quantity: 1)
      first = submit_professional_order
      deliver_professional_order(first)
      @cart.cart_items.create!(product: @product, quantity: 1)
      second = submit_professional_order
      deliver_professional_order(second)
      notes = [ first.reload.delivery_note, second.reload.delivery_note ]
      Current.session = @seller_session
      draft = InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id,
        month: notes.first.delivered_at.in_time_zone("Paris").strftime("%Y-%m"),
        note_ids: notes.map(&:id), key: "rounding")
      version = InvoiceDraftWorkflow.generate!(actor: @seller, draft_id: draft.id, key: "rounding-version")

      error = assert_raises(FiscalAccountingReport::Invalid) do
        FiscalAccountingReport.send(:from_records, records: [ version ])
      end
      assert_equal :preparation_reconciliation, error.code
      assert_instance_of FiscalPreparationReconciliation::Mismatch, error.cause
      assert_equal [ :tax_cents, 2, 1, -1 ],
        [ error.cause.field, error.cause.expected, error.cause.actual, error.cause.difference ]
      assert_equal [ 10, 10 ], notes.map { |note| note.reload.snapshot.fetch("total_cents") }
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
