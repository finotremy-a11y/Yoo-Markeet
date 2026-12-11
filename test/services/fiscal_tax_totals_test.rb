require "test_helper"

class FiscalTaxTotalsTest < ActiveSupport::TestCase
  def entry(base, rate, treatment: "taxable", reference: nil)
    { base_cents: base, tax_rate_percent: rate, tax_treatment: treatment, tax_legal_reference: reference }
  end

  test "rounds tax once on the combined base for each rate" do
    result = FiscalTaxTotals.call(entries: [
      entry(10, BigDecimal("5.5")), entry(10, BigDecimal("5.5")),
      entry(100, BigDecimal("20"))
    ])

    assert_equal [ [ 20, 1, 21 ], [ 100, 20, 120 ] ],
      result.fetch(:rates).map { |rate| rate.values_at(:base_cents, :tax_cents, :total_cents) }
    assert_equal [ 120, 21, 141 ], result.values_at(:base_cents, :tax_cents, :total_cents)
  end

  test "combines distinct qualifications at the same zero rate" do
    result = FiscalTaxTotals.call(entries: [
      entry(100, BigDecimal("0"), treatment: "taxable", reference: "A"),
      entry(50, BigDecimal("0"), treatment: "exempt", reference: "B")
    ])

    assert_equal 1, result.fetch(:rates).size
    assert_equal [ 150, 0, 150 ], result.values_at(:base_cents, :tax_cents, :total_cents)
  end

  test "rounds signed amounts half up" do
    result = FiscalTaxTotals.call(entries: [ entry(-10, BigDecimal("5")) ])
    assert_equal [ -10, -1, -11 ], result.values_at(:base_cents, :tax_cents, :total_cents)
    result = FiscalTaxTotals.call(entries: [ entry(10, BigDecimal("5")) ])
    assert_equal [ 10, 1, 11 ], result.values_at(:base_cents, :tax_cents, :total_cents)
  end

  test "rejects incomplete or inexact fiscal inputs" do
    assert_equal :missing_entries, assert_raises(FiscalTaxTotals::Invalid) { FiscalTaxTotals.call(entries: []) }.code
    [
      [ entry(100, 5.5), :invalid_rate ],
      [ entry(100, BigDecimal("5.50001")), :invalid_rate ],
      [ entry(100, BigDecimal("0"), reference: " "), :missing_zero_rate_reference ],
      [ entry(100, BigDecimal("5.5"), treatment: "exempt"), :invalid_treatment ],
      [ entry(1.0, BigDecimal("20")), :invalid_base ]
    ].each do |value, code|
      error = assert_raises(FiscalTaxTotals::Invalid) { FiscalTaxTotals.call(entries: [ value ]) }
      assert_equal [ code, 0 ], [ error.code, error.index ]
    end
  end
end
