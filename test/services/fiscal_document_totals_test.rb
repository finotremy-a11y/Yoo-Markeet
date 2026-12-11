require "test_helper"

class FiscalDocumentTotalsTest < ActiveSupport::TestCase
  def entry(rate, net, gross: nil, treatment: "taxable", reference: nil)
    { tax_rate_percent: BigDecimal(rate), net_ht_cents: net, gross_ht_cents: gross,
      tax_treatment: treatment, tax_legal_reference: reference }
  end

  test "includes allocated fees in the base before tax is rounded per rate" do
    result = FiscalDocumentTotals.call(entries: [ entry("5.5", 10), entry("5.5", 10) ], fee_cents: 1)
    assert_equal [ 21, 1, 22 ], result.fetch(:totals).values_at(:base_cents, :tax_cents, :total_cents)
    assert_equal 1, result.fetch(:fee_entries).first.fetch(:base_cents)
  end

  test "requires an explicit choice among different qualifications at the same rate" do
    rate = BigDecimal("0")
    entries = [ entry("0", 10, treatment: "taxable", reference: "A"),
      entry("0", 10, treatment: "exempt", reference: "B") ]
    error = assert_raises(FiscalDocumentTotals::Invalid) { FiscalDocumentTotals.call(entries: entries, fee_cents: 1) }
    assert_equal [ :fee_qualification_required, rate ], [ error.code, error.rate ]
    choice = { tax_treatment: "exempt", tax_legal_reference: "B" }
    result = FiscalDocumentTotals.call(entries: entries, fee_cents: 1, fee_qualifications: { rate => choice })
    assert_equal choice, result.fetch(:fee_entries).first.slice(:tax_treatment, :tax_legal_reference)
    assert_equal 0, result.fetch(:totals).fetch(:tax_cents)
    assert_raises(FiscalDocumentTotals::Invalid) do
      FiscalDocumentTotals.call(entries: entries, fee_cents: 1,
        fee_qualifications: { rate => { tax_treatment: "exempt", tax_legal_reference: "unknown" } })
    end
  end

  test "does not assume a zero rate product qualification applies to fees" do
    rate = BigDecimal("0")
    entries = [ entry("0", 10, treatment: "exempt", reference: "A") ]
    assert_raises(FiscalDocumentTotals::Invalid) { FiscalDocumentTotals.call(entries: entries, fee_cents: 1) }
    choice = { tax_treatment: "exempt", tax_legal_reference: "A" }
    result = FiscalDocumentTotals.call(entries: entries, fee_cents: 1, fee_qualifications: { rate => choice })
    assert_equal 11, result.fetch(:totals).fetch(:total_cents)
  end

  test "applies the 20 percent fallback without assigning it to products" do
    entries = [
      entry("5", 0, gross: 0).merge(source_id: 1, quantity: "1", gross_unit_ht_cents: 0, discount_percent: BigDecimal("0")),
      entry("10", 0, gross: 0).merge(source_id: 2, quantity: "1", gross_unit_ht_cents: 0, discount_amount_cents: 0)
    ]
    result = FiscalDocumentTotals.call(entries: entries, fee_cents: 100)
    assert_equal [ 100, 20, 120 ], result.fetch(:totals).values_at(:base_cents, :tax_cents, :total_cents)
    assert_equal :fallback_20, result.fetch(:allocation).fetch(:method)
  end

  test "retains gross unit price and discount metadata for zero price lines" do
    entries = [ entry("20", 0, gross: 100).merge(source_id: 1, quantity: "1", gross_unit_ht_cents: 100,
      discount_percent: BigDecimal("100")) ]
    result = FiscalDocumentTotals.call(entries: entries, fee_cents: 0)
    assert_equal [ { source_id: 1, entry_index: 0, quantity: BigDecimal("1"), gross_unit_ht_cents: 100, gross_ht_cents: 100,
      discount_amount_cents: nil, discount_percent: BigDecimal("100") } ], result.fetch(:zero_price_lines)
    assert_equal 0, result.fetch(:totals).fetch(:total_cents)
  end

  test "rejects a zero price line with missing or inexact metadata" do
    item = entry("20", 0).merge(source_id: 1, quantity: "1", gross_unit_ht_cents: 100,
      discount_percent: BigDecimal("100"))
    [ item.except(:source_id), item.except(:gross_unit_ht_cents), item.except(:discount_percent),
      item.except(:quantity), item.merge(quantity: 1.0), item.merge(gross_ht_cents: 99),
      item.merge(discount_percent: 100.0), item.merge(gross_unit_ht_cents: 100.0) ].each do |invalid|
      assert_raises(FiscalDocumentTotals::Invalid) { FiscalDocumentTotals.call(entries: [ invalid ], fee_cents: 0) }
    end
  end

  test "checks gross bases with the existing half-up line rounding" do
    item = entry("20", 0, gross: 33).merge(source_id: 1, quantity: "0.333", gross_unit_ht_cents: 100,
      discount_percent: BigDecimal("100"))
    result = FiscalDocumentTotals.call(entries: [ item ], fee_cents: 0)
    assert_equal 33, result.fetch(:zero_price_lines).first.fetch(:gross_ht_cents)
  end

  test "uses known gross unit prices and quantities to determine gross allocation bases" do
    entries = [
      entry("5", 0).merge(source_id: 1, quantity: "1", gross_unit_ht_cents: 100, discount_percent: BigDecimal("100")),
      entry("20", 0).merge(source_id: 2, quantity: "1", gross_unit_ht_cents: 300, discount_percent: BigDecimal("100"))
    ]
    result = FiscalDocumentTotals.call(entries: entries, fee_cents: 5)
    assert_equal :gross, result.fetch(:allocation).fetch(:method)
    assert_equal [ 1, 4 ], result.fetch(:allocation).fetch(:rates).map { |rate| rate.fetch(:fee_ht_cents) }
    assert_equal 5, result.fetch(:totals).fetch(:base_cents)
  end

  test "rejects duplicate zero price source identifiers" do
    item = entry("20", 0).merge(source_id: 1, quantity: "1", gross_unit_ht_cents: 100,
      discount_percent: BigDecimal("100"))
    error = assert_raises(FiscalDocumentTotals::Invalid) do
      FiscalDocumentTotals.call(entries: [ item, item.merge(source_id: "1") ], fee_cents: 0)
    end
    assert_equal :duplicate_zero_price_source, error.code
  end
end
