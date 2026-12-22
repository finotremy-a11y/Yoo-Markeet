require "minitest/autorun"
require "bigdecimal"
require_relative "../../app/services/exact_quantity"
require_relative "../../app/services/product_pricing"
require_relative "../../app/services/invoice_draft_source_check"
require_relative "../../app/services/invoice_draft_workflow"

class InvoiceDraftSourceCheckUnitTest < Minitest::Test
  def source
    {
      "professional" => { "customer_id" => 17 },
      "fulfillment" => {
        "point" => { "id" => 1, "mode" => "pickup", "name" => "Synthetic", "location" => "Synthetic" },
        "slot_id" => 1,
        "slot" => { "starts_at" => "2026-12-01T10:00:00Z", "ends_at" => "2026-12-01T11:00:00Z",
          "closes_at" => "2026-12-01T09:00:00Z" }
      },
      "fulfillment_at" => "2026-12-01T10:00:00Z",
      "items" => [ { "id" => 1, "product_name" => "Synthetic", "unit_code" => "kg", "quantity" => "1.5",
        "unit_price_cents" => 200, "line_total_cents" => 300, "price_basis" => "ht" } ],
      "subtotal_cents" => 300, "fee_cents" => 0, "total_cents" => 300
    }
  end

  def reasons(snapshot)
    original = source
    InvoiceDraftSourceCheck.reasons(snapshot:, customer_id: 17, order_customer_id: 17, source_item_ids: [ 1 ],
      order_fulfillment: original.fetch("fulfillment"), order_fulfillment_at: Time.iso8601(original.fetch("fulfillment_at")))
  end

  def note_for(snapshot)
    item = Struct.new(:attributes).new(snapshot.fetch("items").first.dup)
    order = Struct.new(:professional_customer_id, :confirmed_fulfillment, :confirmed_fulfillment_at, :order_items, :attributes)
      .new(17, snapshot.fetch("fulfillment"), Time.iso8601(snapshot.fetch("fulfillment_at")), [ item ],
        snapshot.slice("subtotal_cents", "fee_cents", "total_cents"))
    Struct.new(:snapshot, :professional_customer_id, :order).new(snapshot, 17, order)
  end

  def test_accepts_complete_commercial_source_without_inventing_a_tax_rate
    assert_empty reasons(source)
  end

  def test_rejects_missing_or_different_customer
    assert_includes reasons(source.merge("professional" => {})), :customer_mismatch
    assert_includes reasons(source.merge("professional" => { "customer_id" => 18 })), :customer_mismatch
    assert_includes InvoiceDraftSourceCheck.reasons(snapshot: source, customer_id: 17, order_customer_id: 18,
      source_item_ids: [ 1 ], order_fulfillment: source.fetch("fulfillment"),
      order_fulfillment_at: Time.iso8601(source.fetch("fulfillment_at"))), :customer_mismatch
  end

  def test_requires_a_recorded_fulfillment_confirmation_without_treating_it_as_delivery_proof
    assert_includes reasons(source.merge("fulfillment_at" => nil)), :missing_confirmation
    assert_includes reasons(source.merge("fulfillment_at" => "invalid")), :missing_confirmation
    assert_includes reasons(source.merge("fulfillment" => nil)), :missing_confirmation
    assert_includes reasons(source.merge("fulfillment_at" => "2026-12-01T10:01:00Z")), :confirmation_mismatch
  end

  def test_rejects_a_confirmation_without_a_valid_fulfillment_point_identifier
    [ nil, 0 ].each do |identifier|
      snapshot = source
      snapshot["fulfillment"]["point"]["id"] = identifier
      assert_includes InvoiceDraftSourceCheck.note_reasons(note_for(snapshot)), :missing_confirmation
    end
  end

  def test_rejects_incomplete_or_inconsistent_fulfillment_slot
    snapshot = source
    snapshot["fulfillment"]["slot"].delete("starts_at")
    assert_includes InvoiceDraftSourceCheck.note_reasons(note_for(snapshot)), :missing_confirmation

    snapshot = source
    snapshot["fulfillment"]["slot"]["ends_at"] = snapshot["fulfillment"]["slot"]["starts_at"]
    assert_includes InvoiceDraftSourceCheck.note_reasons(note_for(snapshot)), :missing_confirmation

    note = note_for(source)
    note.order.confirmed_fulfillment_at = nil
    assert_includes InvoiceDraftSourceCheck.note_reasons(note), :missing_confirmation

    note = note_for(source)
    note.order.confirmed_fulfillment = {}
    assert_includes InvoiceDraftSourceCheck.note_reasons(note), :confirmation_mismatch
  end

  def test_rejects_incomplete_lines_and_duplicate_source_identifiers
    snapshot = source
    snapshot["items"].first.delete("price_basis")
    assert_includes reasons(snapshot), :unknown_price_basis
    snapshot = source
    snapshot["items"].first["quantity"] = "0"
    assert_includes reasons(snapshot), :incomplete_lines
    snapshot = source
    snapshot["items"] << snapshot["items"].first.dup
    assert_includes reasons(snapshot), :duplicate_lines
  end

  def test_rejects_line_identifiers_that_do_not_match_the_order
    assert_includes InvoiceDraftSourceCheck.reasons(snapshot: source, customer_id: 17, order_customer_id: 17,
      source_item_ids: [ 2 ], order_fulfillment: source.fetch("fulfillment"),
      order_fulfillment_at: Time.iso8601(source.fetch("fulfillment_at"))), :source_items_mismatch
  end

  def test_detects_conflicting_order_quantities_prices_and_totals
    snapshot = source
    order = snapshot.slice("subtotal_cents", "fee_cents", "total_cents")
    items = snapshot.fetch("items").map(&:dup)
    assert_empty InvoiceDraftSourceCheck.source_consistency_reasons(snapshot:, order:, items:)
    items.first["quantity"] = "2"
    assert_includes InvoiceDraftSourceCheck.source_consistency_reasons(snapshot:, order:, items:), :source_lines_mismatch
    order["total_cents"] = 301
    assert_includes InvoiceDraftSourceCheck.source_consistency_reasons(snapshot:, order:, items:), :source_totals_mismatch
  end

  def test_note_check_uses_the_linked_order_and_its_lines
    note = note_for(source)

    assert_empty InvoiceDraftSourceCheck.note_reasons(note)
    note.order.order_items.first.attributes["quantity"] = "2"
    assert_includes InvoiceDraftSourceCheck.note_reasons(note), :source_lines_mismatch
  end

  def test_workflow_guard_rejects_unverified_fees_and_mixed_bases
    valid = note_for(source)
    InvoiceDraftWorkflow.send(:check_sources!, [ valid ], customer_id: 17)

    fee = note_for(source.merge("fee_cents" => 10, "total_cents" => 310))
    error = assert_raises(InvoiceDraftWorkflow::InvalidSource) do
      InvoiceDraftWorkflow.send(:check_sources!, [ fee ], customer_id: 17)
    end
    assert_equal :fee_attachment_unverified, error.reason

    ttc = source
    ttc["items"].first["price_basis"] = "ttc"
    error = assert_raises(InvoiceDraftWorkflow::InvalidSource) do
      InvoiceDraftWorkflow.send(:check_sources!, [ valid, note_for(ttc) ], customer_id: 17)
    end
    assert_equal :mixed_price_bases, error.reason
  end

  def test_workflow_guard_rejects_a_different_customer
    note = note_for(source)
    note.professional_customer_id = 18

    error = assert_raises(InvoiceDraftWorkflow::InvalidSource) do
      InvoiceDraftWorkflow.send(:check_sources!, [ note ], customer_id: 17)
    end
    assert_equal :customer_mismatch, error.reason
  end

  def test_month_selection_excludes_ineligible_notes_without_accepting_them_manually
    valid = note_for(source)
    invalid = note_for(source.merge("fee_cents" => 10, "total_cents" => 310))
    notes = [ valid, invalid ]

    assert_equal [ valid ], InvoiceDraftWorkflow.send(:select_sources!, notes, customer_id: 17, all_available: true)
    assert_equal [ valid, invalid ], notes
    error = assert_raises(InvoiceDraftWorkflow::InvalidSource) do
      InvoiceDraftWorkflow.send(:select_sources!, notes, customer_id: 17, all_available: false)
    end
    assert_equal :fee_attachment_unverified, error.reason
    assert_equal [ valid, invalid ], notes
    error = assert_raises(InvoiceDraftWorkflow::InvalidSource) do
      InvoiceDraftWorkflow.send(:select_sources!, [ invalid ], customer_id: 17, all_available: true)
    end
    assert_equal :no_eligible_notes, error.reason
  end

  def test_rejects_missing_or_inconsistent_source_totals
    assert_includes reasons(source.merge("total_cents" => nil)), :incomplete_totals
    assert_includes reasons(source.merge("subtotal_cents" => 299, "total_cents" => 299)), :inconsistent_totals
    snapshot = source
    snapshot["items"].first["line_total_cents"] = 299
    snapshot["subtotal_cents"] = 299
    snapshot["total_cents"] = 299
    assert_includes reasons(snapshot), :inconsistent_line_amount
  end

  def test_rejects_fees_without_an_established_attachment
    snapshot = source.merge("fee_cents" => 10, "total_cents" => 310)
    assert_includes reasons(snapshot), :fee_attachment_unverified
  end

  def test_rejects_mixed_commercial_bases_without_fiscal_conversion
    snapshot = source
    snapshot["items"] << snapshot["items"].first.merge("id" => 2, "price_basis" => "ttc")
    snapshot["subtotal_cents"] = 600
    snapshot["total_cents"] = 600
    assert_includes reasons(snapshot), :mixed_price_bases
    ht = source
    ttc = source
    ttc["items"].first["price_basis"] = "ttc"
    refute InvoiceDraftSourceCheck.compatible_price_bases?([ ht, ttc ])
    assert InvoiceDraftSourceCheck.compatible_price_bases?([ ht, source ])
  end

  def test_rejects_an_invalid_source
    assert_equal [ :incomplete_source ], reasons(nil)
  end
end
