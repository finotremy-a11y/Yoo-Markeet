require "test_helper"
require_relative "../test_helpers/professional_scenario_helper"

class BillingB2bSyntheticRetentionTest < ActiveSupport::TestCase
  include ProfessionalScenarioHelper

  setup do
    @previous_billing_enabled = Rails.configuration.x.billing_enabled
    skip "Requires explicit isolated synthetic retention opt-in" unless
      ENV["BILLING_ISOLATED_TEST"] == "1" && ENV[BillingB2bSyntheticIssuance::FLAG] == "1"
    skip "Legacy retention scenarios do not create delivery proofs" if ENV["BILLING_B2B_DELIVERY_PROOF_TEST"] == "1"

    Rails.configuration.x.billing_enabled = true
    BillingIsolatedSchemaGuard.verify!
    build_professional_scenario
    ActsAsTenant.with_tenant(@shop) do
      @order = submit_professional_order
      @delivered = deliver_professional_order(@order)
      @note = @order.reload.delivery_note
      Current.session = @seller_session
      @draft = InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id,
        month: @note.delivered_at.in_time_zone("Paris").strftime("%Y-%m"), note_ids: [ @note.id ], key: "synthetic-retention")
      @version = InvoiceDraftWorkflow.generate!(actor: @seller, draft_id: @draft.id, key: "synthetic-retention-version")
      @issuer = BillingIssuer.create!(shop: @shop, legal_reference: SecureRandom.uuid, legal_identity: { "name" => "TEST" })
      BillingIssuerShop.create!(shop: @shop, billing_issuer: @issuer)
      @document = BillingDocument.create!(shop: @shop, billing_issuer_id: @issuer.id, invoice_draft: @draft,
        invoice_draft_version: @version, kind: "invoice", number: 1, request_key: SecureRandom.uuid,
        amount_cents: 352, issued_on: Date.current, snapshot: @version.snapshot, fiscal_snapshot: {},
        issuer_snapshot: {}, legal_snapshot: {})
    end
  end

  teardown do
    Rails.configuration.x.billing_enabled = @previous_billing_enabled
    Current.reset
  end

  test "marking requires the matching link and replay is idempotent" do
    ActsAsTenant.with_tenant(@shop) do
      assert_raises(BillingB2bSyntheticIssuance::Invalid) do
        BillingB2bSyntheticIssuance.record!(document: @document, note: @note)
      end
      link!
      BillingB2bSyntheticIssuance.transaction(requires_new: true) do
        BillingB2bSyntheticIssuance.record!(document: @document, note: @note)
        raise ActiveRecord::Rollback
      end
      assert_not BillingB2bSyntheticIssuance.exists?(delivery_note_id: @note.id)
      first = BillingB2bSyntheticIssuance.record!(document: @document, note: @note)
      second = BillingB2bSyntheticIssuance.record!(document: @document, note: @note)
      assert_equal first.id, second.id
      assert_equal 1, BillingB2bSyntheticIssuance.where(delivery_note_id: @note.id).count
    end
    ActsAsTenant.without_tenant do
      assert_raises(BillingB2bSyntheticIssuance::Invalid) do
        BillingB2bSyntheticIssuance.record!(document: @document, note: @note)
      end
    end
  end

  test "a marked note is retained while its order and draft copies are anonymized" do
    ActsAsTenant.with_tenant(@shop) do
      link!
      marker = BillingB2bSyntheticIssuance.record!(document: @document, note: @note)
      original = @note.snapshot.deep_dup
      deadline = @delivered.created_at + 60.months

      assert_equal [ 1, 0 ], RetentionPurge.new(deadline).orders(nil)
      assert_equal original, @note.reload.snapshot
      assert_nil @note.professional_customer_id
      assert_nil @note.anonymized_at
      assert_equal deadline, marker.reload.source_detached_at
      assert @order.reload.anonymized_at?
      assert_nil @order.professional_customer_id
      assert_nil @draft.reload.professional_customer_id
      assert @version.reload.redacted_at?
      assert_not @version.snapshot.fetch("deliveries").sole.fetch("content").key?("professional")
      assert_equal 1, BillingB2bSyntheticRetention.reassess!(at: deadline)[:unknown]
    end
  end

  test "an invoice attached through a draft without a delivery link blocks anonymization" do
    ActsAsTenant.with_tenant(@shop) do
      deadline = @delivered.created_at + 60.months
      assert_raises(BillingB2bSyntheticIssuance::Invalid) { RetentionPurge.new(deadline).orders(nil) }
      assert_nil @note.reload.anonymized_at
      assert_nil @order.reload.anonymized_at
    end
  end

  test "an invoice link without a verified issuance blocks anonymization" do
    ActsAsTenant.with_tenant(@shop) do
      link!
      deadline = @delivered.created_at + 60.months
      assert_raises(BillingB2bSyntheticIssuance::Invalid) { RetentionPurge.new(deadline).orders(nil) }
      assert_nil @note.reload.anonymized_at
      assert_nil @order.reload.anonymized_at
    end
  end

  test "a different live note keeps the draft customer until its own anonymization" do
    ActsAsTenant.with_tenant(@shop) do
      @cart.cart_items.create!(product: @product, quantity: 1)
      other_order = submit_professional_order
      other_event = deliver_professional_order(other_order)
      other_note = other_order.reload.delivery_note
      OrderEvent.where(id: other_event.id).update_all(created_at: @delivered.created_at + 1.day)
      InvoiceDraftDelivery.create!(shop: @shop, invoice_draft: @draft, delivery_note: other_note)
      link!
      BillingDocumentDelivery.create!(shop: @shop, billing_document: @document, delivery_note: other_note)
      BillingB2bSyntheticIssuance.record!(document: @document, note: @note)
      BillingB2bSyntheticIssuance.record!(document: @document, note: other_note)

      RetentionPurge.new(@delivered.created_at + 60.months).orders(nil)
      assert_nil @note.reload.professional_customer_id
      assert_equal @customer.id, @draft.reload.professional_customer_id
      assert_nil other_note.reload.anonymized_at

      RetentionPurge.new(@delivered.created_at + 1.day + 60.months).orders(nil)
      assert_nil other_note.reload.anonymized_at
      assert_nil other_note.professional_customer_id
      assert_nil @draft.reload.professional_customer_id
      assert_nil @note.reload.anonymized_at
    end
  end

  test "an active order hold stops anonymization before targeted retention" do
    ActsAsTenant.with_tenant(@shop) do
      link!
      marker = BillingB2bSyntheticIssuance.record!(document: @document, note: @note)
      hold = RetentionHold.create!(record_type: "Order", record_id: @order.id, placed_by: @seller,
        placed_at: Time.current, reason: "Synthetic dispute")
      deadline = @delivered.created_at + 60.months
      assert_equal [ 0, 1 ], RetentionPurge.new(deadline).orders(nil)
      assert_nil marker.reload.source_detached_at
      assert_nil @order.reload.anonymized_at

      hold.update!(released_at: deadline)
      assert_equal [ 1, 0 ], RetentionPurge.new(deadline).orders(nil)
      assert marker.reload.source_detached_at
    end
  end

  test "reassessment includes anonymized orders and rechecks a later hold" do
    ActsAsTenant.with_tenant(@shop) do
      link!
      BillingB2bSyntheticIssuance.record!(document: @document, note: @note)
      deadline = @delivered.created_at + 60.months
      RetentionPurge.new(deadline).orders(nil)
      hold = RetentionHold.create!(record_type: "Order", record_id: @order.id, placed_by: @seller,
        placed_at: deadline, reason: "Synthetic accounting dispute")

      assert_equal 1, BillingB2bSyntheticRetention.reassess!(at: deadline + 20.years)[:held]
      hold.update!(released_at: deadline + 21.years)
      assert_equal 1, BillingB2bSyntheticRetention.reassess!(at: deadline + 21.years)[:unknown]
      assert_nil @note.reload.anonymized_at
    end
  end

  private
    def link!
      BillingDocumentDelivery.create!(shop: @shop, billing_document: @document, delivery_note: @note)
    end
end
