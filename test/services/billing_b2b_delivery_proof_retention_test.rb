if ENV["RAILS_ENV"] == "test" && ENV["BILLING_ISOLATED_TEST"] == "1" &&
    ENV["BILLING_B2B_DELIVERY_PROOF_TEST"] == "1" && ENV["BILLING_B2B_SYNTHETIC_RETENTION_TEST"] == "1" &&
    ENV["ACTIVE_STORAGE_TEST_ROOT"].to_s != ""
  require_relative "../../config/environment"
  require_relative "../../lib/billing_isolated_schema_guard"
  BillingIsolatedSchemaGuard.verify!
  require "test_helper"

  class BillingB2bDeliveryProofRetentionTest < ActiveSupport::TestCase
    self.use_transactional_tests = false
    self.fixture_table_names = []
    parallelize(workers: 1)

    setup do
      @previous_billing_enabled = Rails.configuration.x.billing_enabled
      Rails.configuration.x.billing_enabled = true
      BillingB2bSyntheticIssuance.verify_access!
      BillingB2bDeliveryProofAccess.verify!

      @owner = synthetic_user(seller: true)
      @buyer = synthetic_user
      application = SellerApplication.create!(user: @owner, status: "accepted")
      @shop = Shop.create!(user: @owner, seller_application: application, name: "Synthetic proof retention")
      @owner_session = @owner.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 1)
      ActsAsTenant.current_tenant = @shop
      Current.session = @owner_session
      customer = @customer = ProfessionalCustomer.create!(name: "Synthetic customer")
      professional = { "customer_id" => customer.id, "name" => customer.name }
      point = FulfillmentPoint.create!(name: "Synthetic pickup", mode: "pickup", location: "Synthetic")
      slot = point.fulfillment_slots.create!(shop: @shop, starts_at: 2.days.from_now,
        ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 10)
      @order = Order.create!(user: @buyer, fulfillment_slot: slot, professional_customer: customer,
        submission_key: SecureRandom.uuid, summary_digest: "synthetic",
        summary: { "point" => { "mode" => "pickup" }, "professional" => professional }, status: "delivered",
        fulfillment_confirmation_required: false, subtotal_cents: 0, fee_cents: 0, total_cents: 0)
      product = Product.create!(name: "Synthetic item", unit_code: "kg", minimum_quantity: "0.001",
        quantity_step: "0.001", published: true)
      item = @order.order_items.create!(product:, product_name: product.name, unit_code: "kg",
        quantity: "2.125", minimum_quantity: "0.001", quantity_step: "0.001",
        unit_price_cents: 0, line_total_cents: 0, price_rule: {})
      event = OrderEvent.create!(shop: @shop, order: @order, actor: @owner, session_id: @owner_session.id,
        actor_role: "seller", action: "deliver", from_status: "ready", to_status: "delivered", created_at: 6.years.ago)
      @note = DeliveryNote.create!(shop: @shop, order: @order, order_event: event, professional_customer: customer,
        delivered_at: event.created_at, snapshot: { "professional" => professional,
          "items" => [ { "id" => item.id, "quantity" => "2.125" } ] })
      @proof = BillingB2bDeliveryProofWorkflow.record!(note: @note, actual_at: 1.day.ago.iso8601(6),
        items: [ { order_item_id: item.id, quantity: "2.125" } ], request_key: SecureRandom.uuid)

      @admin = synthetic_user
      @admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Key")
      MfaRecoveryCode.generate_for!(user: @admin)
      PlatformAdminPromotion.call(user: @admin)
      @admin_session = @admin.sessions.create!(mfa_verified_at: Time.current)
    end

    teardown do
      Rails.configuration.x.billing_enabled = @previous_billing_enabled
      Current.reset
      ActsAsTenant.current_tenant = nil
    end

    test "an unbilled proof is reassessed after its order was anonymized" do
      anonymize_source!
      Current.session = @admin_session
      result = BillingB2bDeliveryProofRetention.reassess!(actor: @admin).find { |entry| entry.proof_id == @proof.id }
      assert_equal :review_required, result.status
      assert_nil @order.reload.professional_customer_id
      assert_equal "Synthetic customer", @proof.reload.customer_name
    end

    test "a contest blocks review independently of an order hold" do
      BillingB2bDeliveryProofWorkflow.contest!(note: @note, reason: "dispute", request_key: SecureRandom.uuid)
      anonymize_source!
      Current.session = @admin_session
      result = BillingB2bDeliveryProofRetention.reassess!(actor: @admin).find { |entry| entry.proof_id == @proof.id }
      assert_equal :contested, result.status
      assert_not RetentionHold.active.exists?(record_type: "Order", record_id: @order.id)
    end

    test "an order hold independently blocks review" do
      anonymize_source!
      Current.session = @admin_session
      RetentionHold.place!(record: @order.reload, reason: "Synthetic dispute", actor: @admin)
      result = BillingB2bDeliveryProofRetention.reassess!(actor: @admin).find { |entry| entry.proof_id == @proof.id }
      assert_equal :held, result.status
    end

    test "an invoice link without a synthetic issuance marker is unknown" do
      link_invoice!
      anonymize_source!
      Current.session = @admin_session
      result = BillingB2bDeliveryProofRetention.reassess!(actor: @admin).find { |entry| entry.proof_id == @proof.id }
      assert_equal :unknown, result.status
    end

    test "an invoice source without a delivery link is unknown" do
      link_invoice!(link: false)
      anonymize_source!
      Current.session = @admin_session
      result = BillingB2bDeliveryProofRetention.reassess!(actor: @admin).find { |entry| entry.proof_id == @proof.id }
      assert_equal :unknown, result.status
    end

    test "a marked synthetic invoice extends retention to its confirmed accounting closure" do
      document = link_invoice! do |invoice|
        BillingB2bSyntheticIssuance.record!(document: invoice, note: @note)
      end
      BillingAccountingPeriod.create!(shop: @shop, billing_issuer_id: document.billing_issuer_id,
        starts_on: Date.current.beginning_of_year, closed_on: Date.current, confirmed_at: Time.current,
        confirmed_by_id: @owner.id, evidence_reference: "TEST", change_reason: "Synthetic closure")
      Current.session = @admin_session
      result = BillingB2bDeliveryProofRetention.reassess!(actor: @admin).find { |entry| entry.proof_id == @proof.id }
      assert_equal :retain, result.status
      assert_equal Date.current >> 120, result.invoice_retention_until
    end

    test "a contest blocks review even when the proof is linked to an invoice" do
      link_invoice! do |invoice|
        BillingB2bSyntheticIssuance.record!(document: invoice, note: @note)
      end
      BillingB2bDeliveryProofWorkflow.contest!(note: @note, reason: "dispute", request_key: SecureRandom.uuid)
      Current.session = @admin_session
      result = BillingB2bDeliveryProofRetention.reassess!(actor: @admin).find { |entry| entry.proof_id == @proof.id }
      assert_equal :contested, result.status
    end

    test "anonymized orders with ambiguous terminal events remain unknown" do
      OrderEvent.create!(shop: @shop, order: @order, actor: @owner, session_id: @owner_session.id,
        actor_role: "seller", action: "deliver", from_status: "ready", to_status: "delivered", created_at: 5.years.ago)
      anonymize_source!
      Current.session = @admin_session
      result = BillingB2bDeliveryProofRetention.reassess!(actor: @admin).find { |entry| entry.proof_id == @proof.id }
      assert_equal :unknown, result.status
    end

    private
      def synthetic_user(seller: false)
        User.create!(email_address: "b2b-retention-#{SecureRandom.uuid}@example.test",
          password: "synthetic-password", email_verified_at: Time.current, seller:)
      end

      def anonymize_source!
        DeliveryNote.where(id: @note.id, shop_id: @shop.id).update_all(
          snapshot: @note.snapshot.slice("items"), professional_customer_id: nil, anonymized_at: Time.current)
        Order.where(id: @order.id, shop_id: @shop.id).update_all(
          user_id: nil, fulfillment_slot_id: nil, professional_customer_id: nil, submission_key: nil,
          summary_digest: nil, summary: { "point" => { "mode" => "pickup", "name" => nil, "location" => nil } },
          anonymized_at: Time.current)
      end

      def link_invoice!(link: true)
        issuer = BillingIssuer.create!(shop: @shop, legal_reference: SecureRandom.uuid, legal_identity: { "name" => "TEST" })
        BillingIssuerShop.create!(shop: @shop, billing_issuer: issuer)
        draft = InvoiceDraft.create!(shop: @shop, professional_customer: @customer,
          month: Date.current.beginning_of_month, preparation_key: SecureRandom.uuid)
        InvoiceDraftDelivery.create!(shop: @shop, invoice_draft: draft, delivery_note: @note) unless link
        version = InvoiceDraftVersion.create!(shop: @shop, invoice_draft: draft, number: 1,
          generation_key: SecureRandom.uuid, snapshot: { "deliveries" => [] })
        BillingDocument.transaction do
          Shop.lock.find(@shop.id)
          document = BillingDocument.create!(shop: @shop, billing_issuer_id: issuer.id, invoice_draft: draft,
            invoice_draft_version: version, kind: "invoice", number: 1, request_key: SecureRandom.uuid,
            amount_cents: 1, issued_on: Date.current, snapshot: version.snapshot, fiscal_snapshot: {},
            issuer_snapshot: {}, legal_snapshot: {})
          BillingDocumentDelivery.create!(shop: @shop, billing_document: document, delivery_note: @note) if link
          yield document if block_given?
          document
        end
      end
  end
else
  raise "B2B proof retention tests require the explicit isolated laboratory"
end
