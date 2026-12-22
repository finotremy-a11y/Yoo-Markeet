require "minitest/autorun"
require "bigdecimal"
require_relative "../../app/services/fiscal_rate"
require_relative "../../app/services/fiscal_fee_allocation"

class FiscalFeeAllocationUnitTest < Minitest::Test
  def entry(rate, net:, gross:)
    { tax_rate_percent: BigDecimal(rate), net_ht_cents: net, gross_ht_cents: gross,
      tax_treatment: "taxable", tax_legal_reference: nil }
  end

  def test_refuses_positive_fees_with_multiple_rates_and_zero_bases
    entries = [ entry("3", net: 0, gross: 0), entry("7", net: 0, gross: 0) ]
    original = entries.map(&:dup)

    error = assert_raises(FiscalFeeAllocation::Invalid) { FiscalFeeAllocation.call(fee_cents: 10, entries:) }

    assert_equal :zero_fee_allocation_bases, error.code
    assert_equal original, entries
  end

  def test_preserves_gross_allocation_when_net_bases_are_zero
    entries = [ entry("3", net: 0, gross: 100), entry("7", net: 0, gross: 300) ]
    result = FiscalFeeAllocation.call(fee_cents: 5, entries:)

    assert_equal :gross, result.fetch(:method)
    assert_equal [ [ BigDecimal("3"), 1 ], [ BigDecimal("7"), 4 ] ],
      result.fetch(:rates).map { |row| row.values_at(:tax_rate_percent, :fee_ht_cents) }
  end

  def test_preserves_zero_fees_with_multiple_zero_bases
    entries = [ entry("3", net: 0, gross: 0), entry("7", net: 0, gross: 0) ]
    result = FiscalFeeAllocation.call(fee_cents: 0, entries:)

    assert_equal :net, result.fetch(:method)
    assert_equal [ [ BigDecimal("3"), 0 ], [ BigDecimal("7"), 0 ] ],
      result.fetch(:rates).map { |row| row.values_at(:tax_rate_percent, :fee_ht_cents) }
  end

  def test_preserves_single_rate_allocation_with_zero_bases
    result = FiscalFeeAllocation.call(fee_cents: 10, entries: [ entry("3", net: 0, gross: 0) ])

    assert_equal :single_rate, result.fetch(:method)
    assert_equal [ [ BigDecimal("3"), 10 ] ],
      result.fetch(:rates).map { |row| row.values_at(:tax_rate_percent, :fee_ht_cents) }
  end

  def test_refuses_missing_gross_base_instead_of_guessing_a_rate
    entries = [ entry("3", net: 0, gross: nil), entry("7", net: 0, gross: 0) ]

    error = assert_raises(FiscalFeeAllocation::Invalid) { FiscalFeeAllocation.call(fee_cents: 10, entries:) }

    assert_equal :missing_gross_base, error.code
  end
end
