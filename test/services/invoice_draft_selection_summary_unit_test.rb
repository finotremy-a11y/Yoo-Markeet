require "minitest/autorun"
require_relative "../../app/services/invoice_draft_source_check"
require_relative "../../app/services/invoice_draft_selection_summary"

class InvoiceDraftSelectionSummaryUnitTest < Minitest::Test
  Note = Struct.new(:id, :snapshot)

  def note(id, basis, cents)
    Note.new(id, { "items" => [ { "price_basis" => basis } ], "total_cents" => cents })
  end

  def summarize(*notes, reasons: {})
    InvoiceDraftSelectionSummary.call(notes:, reasons: notes.to_h { |item| [ item.id, reasons.fetch(item.id, []) ] })
  end

  def test_sums_only_a_single_known_commercial_basis_in_cents
    ht = summarize(note(1, "ht", 151), note(2, "ht", 302))
    assert_equal "ht", ht.basis
    assert_equal 453, ht.amount_cents
    assert_empty ht.errors
    ttc = summarize(note(3, "ttc", 123), note(4, "ttc", 0))
    assert_equal "ttc", ttc.basis
    assert_equal 123, ttc.amount_cents
  end

  def test_rejects_mixed_and_unknown_bases_without_a_total
    mixed = summarize(note(1, "ht", 151), note(2, "ttc", 302))
    assert_nil mixed.amount_cents
    assert_includes mixed.errors, :mixed_price_bases
    unknown = summarize(note(1, "ht", 151), note(2, nil, 302))
    assert_nil unknown.amount_cents
    assert_includes unknown.errors, :unknown_basis
    both = summarize(note(1, "ht", 151), note(2, "ttc", 302), note(3, nil, 1))
    assert_nil both.amount_cents
    assert_includes both.errors, :mixed_price_bases
    assert_includes both.errors, :unknown_basis
  end

  def test_rejects_incomplete_or_ineligible_sources_and_does_not_invent_an_empty_total
    [ summarize(Note.new(1, nil)), summarize(note(1, "ht", nil)),
      summarize(note(1, "ht", 151), reasons: { 1 => [ :fee_attachment_unverified ] }) ].each do |result|
      assert_nil result.amount_cents
      assert_includes result.errors, :invalid_sources
    end
    empty = summarize
    assert_nil empty.amount_cents
    assert_nil empty.basis
    assert_empty empty.errors
  end
end
