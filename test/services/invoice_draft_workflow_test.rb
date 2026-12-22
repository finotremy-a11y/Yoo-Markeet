require "test_helper"
require "pdf/reader"
require_relative "../test_helpers/professional_scenario_helper"

class InvoiceDraftWorkflowTest < ActiveSupport::TestCase
  include ProfessionalScenarioHelper

  setup do
    build_professional_scenario
    ActsAsTenant.with_tenant(@shop) do
      @order = submit_professional_order
      deliver_professional_order(@order)
      @note = @order.reload.delivery_note
    end
    @month = @note.delivered_at.in_time_zone("Paris").strftime("%Y-%m")
  end

  teardown { Current.reset }

  test "an obsolete seller context cannot prepare an invoice draft" do
    @seller_session.update!(selected_shop_id: @shop.id, shop_context_version: 2)
    Current.set(shop_context_snapshot: [ @seller_session.id, @shop.id, 1 ]) do
      ActsAsTenant.with_tenant(@shop) do
        assert_no_difference "InvoiceDraft.count" do
          assert_raises(ShopSelection::StaleContext) { prepare }
        end
      end
    end
  end

  test "monthly preparation freezes historical delivered prices recipients and fees on every version" do
    ActsAsTenant.with_tenant(@shop) do
      draft = prepare
      assert_equal "preparing", draft.status
      assert_equal @customer.id, draft.professional_customer_id
      first = generate(draft, "first")
      original = first.snapshot.deep_dup
      @customer.update!(name: "New name", payment_terms: "New terms")
      @contact.update!(name: "New recipient", archived_at: Time.current)
      @product.update!(name: "New product name")
      @product.price_rules.where(customer_type: "professional").update_all(superseded_at: Time.current)
      @product.price_rules.create!(shop: @shop, created_by: @seller, customer_type: "professional", price_cents: 9999)
      second = generate(draft, "second")
      assert_equal [ 1, 2 ], [ first.number, second.number ]
      assert_equal original, second.snapshot
      assert_equal original, first.reload.snapshot
      assert_equal 302, second.snapshot.fetch("subtotal_cents")
      assert_equal 50, second.snapshot.fetch("fee_cents")
      assert_equal 352, second.snapshot.fetch("total_cents")
      content = second.snapshot.fetch("deliveries").sole.fetch("content")
      assert_equal "Destinataire initial", content.dig("professional", "recipients", "delivery", "name")
      assert_equal "Pommes", content.fetch("items").sole.fetch("product_name")
      assert_equal 151, content.fetch("items").sole.fetch("unit_price_cents")
      assert_equal "2.0", content.fetch("items").sole.fetch("quantity")
      assert_equal "generated", draft.reload.status
      assert_equal [ "prepare", "generate", "generate" ], draft.invoice_draft_events.order(:id).pluck(:action)
      assert_equal [ @seller.id ], draft.invoice_draft_events.distinct.pluck(:actor_id)
      assert_raises(ActiveRecord::RecordNotSaved) { second.update!(snapshot: { "changed" => true }) }
      second.reload
      assert_raises(ActiveRecord::RecordNotSaved) { draft.update!(month: 1.month.ago.to_date.beginning_of_month) }
      [ first, second ].each do |version|
        reader = PDF::Reader.new(StringIO.new(DraftDocumentPdf.invoice(version, deliveries: version.snapshot.fetch("deliveries"), masked: false)))
        assert_includes reader.pages.map(&:text).join, "Destinataire initial"
        reader.pages.each { |page| assert_includes page.text, "BROUILLON — NON ÉMIS" }
      end
    end
  end

  test "one active inclusion per note is enforced and idempotent replays do not create copies" do
    ActsAsTenant.with_tenant(@shop) do
      draft = prepare(key: "same")
      assert_equal draft.id, prepare(key: "same").id
      assert_raises(InvoiceDraftWorkflow::AlreadyIncluded) { prepare(key: "different") }
      first = generate(draft, "same-generation")
      assert_equal first.id, generate(draft, "same-generation").id
      assert_equal 1, draft.invoice_draft_deliveries.count
      assert_equal 1, draft.invoice_draft_versions.count
      assert_equal 2, draft.invoice_draft_events.count
      other = InvoiceDraft.create!(shop: @shop, professional_customer: @customer, month: draft.month, preparation_key: "direct")
      assert_raises(ActiveRecord::RecordNotUnique) do
        InvoiceDraftDelivery.transaction(requires_new: true) do
          other.invoice_draft_deliveries.create!(shop: @shop, delivery_note: @note)
        end
      end
    end
  end

  test "explicit abandonment releases selection once without deleting versions notes orders or stock" do
    ActsAsTenant.with_tenant(@shop) do
      draft = prepare
      version = generate(draft, "version")
      original = version.snapshot.deep_dup
      before = @product.inventory.reload.attributes
      2.times { InvoiceDraftWorkflow.abandon!(actor: @seller, draft_id: draft.id) }
      assert_equal "abandoned", draft.reload.status
      assert_equal 1, draft.invoice_draft_events.where(action: "abandon").count
      assert_equal draft.abandoned_at, draft.invoice_draft_deliveries.sole.released_at
      assert_equal original, version.reload.snapshot
      assert_equal before, @product.inventory.reload.attributes
      assert_equal "delivered", @order.reload.status
      assert_equal @note.id, @order.delivery_note.id
      assert_raises(InvoiceDraftWorkflow::InvalidTransition) { generate(draft, "late") }
      replacement = prepare(key: "replacement")
      assert_equal @note.id, replacement.delivery_notes.sole.id
      assert_equal 2, InvoiceDraftDelivery.where(delivery_note: @note).count
      assert_equal 1, InvoiceDraftDelivery.where(delivery_note: @note, released_at: nil).count
    end
  end

  test "Paris calendar month includes its opening instant and excludes the following opening instant" do
    ActsAsTenant.with_tenant(@shop) do
      start_at, end_at = InvoiceDraft.month_bounds(Date.new(2026, 3, 1))
      assert_equal Time.utc(2026, 2, 28, 23), start_at
      assert_equal Time.utc(2026, 3, 31, 22), end_at
      @note.update_columns(delivered_at: start_at)
      draft = prepare(month: "2026-03")
      assert_equal [ @note.id ], draft.delivery_notes.pluck(:id)
      InvoiceDraftWorkflow.abandon!(actor: @seller, draft_id: draft.id)
      @note.update_columns(delivered_at: end_at)
      assert_raises(InvoiceDraftWorkflow::InvalidSelection) { prepare(month: "2026-03", key: "outside") }
      assert_equal @note.id, prepare(month: "2026-04", key: "next-month").delivery_notes.sole.id
    end
  end

  test "all month preparation combines historical totals once and excludes already selected notes" do
    ActsAsTenant.with_tenant(@shop) do
      first = prepare
      @cart.cart_items.create!(product: @product, quantity: 1)
      second_order = submit_professional_order
      deliver_professional_order(second_order)
      all = InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id, month: @month,
        note_ids: [], key: "whole-month", all_available: true)
      assert_equal [ second_order.reload.delivery_note.id ], all.delivery_notes.pluck(:id)
      assert_equal all.id, InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id, month: @month,
        note_ids: [], key: "whole-month", all_available: true).id
      InvoiceDraftWorkflow.abandon!(actor: @seller, draft_id: first.id)
      InvoiceDraftWorkflow.abandon!(actor: @seller, draft_id: all.id)
      combined = InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id, month: @month,
        note_ids: [], key: "combined", all_available: true)
      version = generate(combined, "combined")
      assert_equal 2, version.snapshot.fetch("deliveries").size
      assert_equal 453, version.snapshot.fetch("subtotal_cents")
      assert_equal 100, version.snapshot.fetch("fee_cents")
      assert_equal 553, version.snapshot.fetch("total_cents")
    end
  end

  test "incomplete sources are rejected before creating selected or monthly preparations" do
    ActsAsTenant.with_tenant(@shop) do
      reasons = InvoiceDraftSourceCheck.note_reasons(@note)
      assert_includes reasons, :unknown_price_basis
      assert_includes reasons, :fee_attachment_unverified

      selected_error = assert_raises(InvoiceDraftWorkflow::InvalidSource) { prepare }
      assert_equal :unknown_price_basis, selected_error.reason
      monthly_error = assert_raises(InvoiceDraftWorkflow::InvalidSource) do
        InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id, month: @month,
          note_ids: [], key: "incomplete-month", all_available: true)
      end
      assert_equal :no_eligible_notes, monthly_error.reason
      assert_empty InvoiceDraft.all
      assert_empty InvoiceDraftDelivery.all
      assert_empty InvoiceDraftEvent.all
    end
  end

  test "an existing preparation cannot generate a new version from incomplete sources" do
    ActsAsTenant.with_tenant(@shop) do
      draft = InvoiceDraft.create!(shop: @shop, professional_customer: @customer,
        month: Date.strptime("#{@month}-01", "%Y-%m-%d"), preparation_key: "existing-incomplete")
      draft.invoice_draft_deliveries.create!(shop: @shop, delivery_note: @note)

      error = assert_raises(InvoiceDraftWorkflow::InvalidSource) { generate(draft, "incomplete-generation") }
      assert_equal :unknown_price_basis, error.reason
      assert_equal "preparing", draft.reload.status
      assert_empty draft.invoice_draft_versions
      assert_empty draft.invoice_draft_events
    end
  end

  test "invalid duplicate foreign client and unauthorized selections cannot create partial preparations" do
    ActsAsTenant.with_tenant(@shop) do
      other = ProfessionalCustomer.create!(name: "Other organisation")
      assert_raises(InvoiceDraftWorkflow::InvalidSelection) { prepare(note_ids: [ @note.id, @note.id ]) }
      assert_raises(InvoiceDraftWorkflow::InvalidSelection) { prepare(note_ids: []) }
      assert_raises(InvoiceDraftWorkflow::InvalidSelection) { prepare(note_ids: [ @note.id, 0 ]) }
      assert_raises(InvoiceDraftWorkflow::InvalidSelection) { prepare(month: "2026-13") }
      assert_raises(InvoiceDraftWorkflow::InvalidSelection) { prepare(customer_id: other.id) }
      Current.session = @buyer_session
      assert_raises(Pundit::NotAuthorizedError) { prepare }
      assert_empty InvoiceDraft.all
      assert_empty InvoiceDraftDelivery.all
    end
  end

  test "late failure while recording generation rolls back version number state and history" do
    ActsAsTenant.with_tenant(@shop) do
      draft = prepare
      fail_event = -> { throw :abort if action == "generate" }
      InvoiceDraftEvent.set_callback(:create, :before, fail_event)
      begin
        assert_raises(ActiveRecord::RecordNotSaved) { generate(draft, "failed") }
      ensure
        InvoiceDraftEvent.skip_callback(:create, :before, fail_event)
      end
      assert_equal "preparing", draft.reload.status
      assert_equal 0, draft.version_count
      assert_empty draft.invoice_draft_versions
      assert_equal [ "prepare" ], draft.invoice_draft_events.pluck(:action)
      assert_equal 1, generate(draft, "retry").number
    end
  end

  test "source order retention redacts copies in all versions but never deletes drafts or sources" do
    ActsAsTenant.with_tenant(@shop) do
      draft = prepare
      first = generate(draft, "first")
      second = generate(draft, "second")
      submitted_at = Time.current
      authorization = PlatformExportAuthorization.create!(
        shop: @shop,
        requested_by: @seller,
        purpose: "Synthetic source redaction test",
        recipient: "Synthetic accounting recipient",
        status: "pending",
        scope_version: 1,
        scope_digest: "a" * 64,
        submitted_at:,
        pending_expires_at: submitted_at + 168.hours
      )
      export_item = authorization.items.create!(
        shop: @shop,
        source_type: "invoice_draft_version",
        source_shop_id: @shop.id,
        invoice_draft_id: draft.id,
        invoice_draft_version_id: first.id,
        source_reference: SecureRandom.uuid,
        snapshot_digest: "b" * 64
      )
      InvoiceDraftWorkflow.abandon!(actor: @seller, draft_id: draft.id)
      deadline = @note.order_event.created_at + 60.months
      hold = RetentionHold.create!(record_type: "Order", record_id: @order.id,
        placed_by: @seller, placed_at: Time.current, reason: "Dispute")
      RetentionPurge.new(deadline).orders(nil)
      assert_nil first.reload.redacted_at
      hold.update!(released_at: deadline)
      RetentionPurge.new(deadline).orders(nil)
      [ first, second ].each do |version|
        version.reload
        assert_equal deadline, version.redacted_at
        content = version.snapshot.fetch("deliveries").sole.fetch("content")
        assert_not content.key?("professional")
        assert_not content.key?("fulfillment")
        assert_equal 352, version.snapshot.fetch("total_cents")
        text = PDF::Reader.new(StringIO.new(DraftDocumentPdf.invoice(version, deliveries: version.snapshot.fetch("deliveries"), masked: false))).pages.map(&:text).join
        assert_not_includes text, "Destinataire initial"
        assert_includes text, "BROUILLON — NON ÉMIS"
      end
      assert_nil draft.reload.professional_customer_id
      assert_equal "abandoned", draft.status
      assert @note.reload.anonymized_at
      assert @order.reload.anonymized_at
      assert @customer.reload.persisted?
      assert @contact.reload.persisted?
      assert_equal 2, draft.invoice_draft_versions.count
      export_item.reload
      assert_nil export_item.invoice_draft_version_id
      assert_nil export_item.invoice_draft_id
      assert_nil export_item.source_shop_id
      assert_equal deadline, export_item.source_unavailable_at
      assert_equal "Invoice draft version source redacted", export_item.source_unavailable_reason
    end
  end

  test "generation debug SQL logs redact the document snapshot instead of its personal recipients" do
    ActsAsTenant.with_tenant(@shop) do
      draft = prepare
      output = StringIO.new
      original_logger = ActiveRecord::Base.logger
      begin
        ActiveRecord::Base.logger = ActiveSupport::Logger.new(output)
        generate(draft, "private-generation")
      ensure
        ActiveRecord::Base.logger = original_logger
      end
      assert_includes output.string, "invoice_draft_versions"
      assert_includes output.string, "[FILTERED]"
      assert_not_includes output.string, "Destinataire initial"
      assert_not_includes output.string, @buyer.email_address
    end
  end

  private
    def prepare(key: "prepare", month: @month, note_ids: [ @note.id ], customer_id: @customer.id)
      InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: customer_id, month: month, note_ids: note_ids, key: key)
    end

    def generate(draft, key)
      InvoiceDraftWorkflow.generate!(actor: @seller, draft_id: draft.id, key: key)
    end
end
