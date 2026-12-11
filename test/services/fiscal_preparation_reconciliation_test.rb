require "test_helper"

class FiscalPreparationReconciliationTest < ActiveSupport::TestCase
  def source(id, base, rate)
    entries = [ { base_cents: base, tax_rate_percent: BigDecimal(rate), tax_treatment: "taxable" } ]
    { source_id: id, currency: "EUR", entries: entries, totals: FiscalTaxTotals.call(entries: entries) }
  end

  test "reconciles independent sources when the grouped tax agrees" do
    result = FiscalPreparationReconciliation.call(sources: [ source(1, 100, "20"), source(2, 200, "20") ])
    assert_equal [ "EUR", 300, 60, 360 ], result.values_at(:currency, :base_cents, :tax_cents, :total_cents)
  end

  test "reports a preparation-wide rounding difference without adjusting sources" do
    first = source(1, 10, "5.5")
    second = source(2, 10, "5.5")
    error = assert_raises(FiscalPreparationReconciliation::Mismatch) do
      FiscalPreparationReconciliation.call(sources: [ first, second ])
    end
    assert_nil error.source_id
    assert_equal BigDecimal("5.5"), error.rate
    assert_equal [ :tax_cents, 2, 1, -1 ], [ error.field, error.expected, error.actual, error.difference ]
    assert_equal [ 1, 1 ], [ first, second ].map { |item| item.fetch(:totals).fetch(:tax_cents) }
  end

  test "does not allow source errors to cancel out" do
    first = source(1, 100, "20")
    second = source(2, 100, "20")
    first[:totals][:rates][0][:tax_cents] += 1
    second[:totals][:rates][0][:tax_cents] -= 1
    error = assert_raises(FiscalPreparationReconciliation::Mismatch) do
      FiscalPreparationReconciliation.call(sources: [ first, second ])
    end
    assert_equal [ 1, :tax_cents, -1 ], [ error.source_id, error.field, error.difference ]
  end

  test "does not allow differences between rates to cancel out" do
    sources = [ 1, 2 ].map do |id|
      entries = [
        { base_cents: 10, tax_rate_percent: BigDecimal("5.5"), tax_treatment: "taxable" },
        { base_cents: 2, tax_rate_percent: BigDecimal("20"), tax_treatment: "taxable" }
      ]
      { source_id: id, currency: "EUR", entries: entries, totals: FiscalTaxTotals.call(entries: entries) }
    end
    error = assert_raises(FiscalPreparationReconciliation::Mismatch) do
      FiscalPreparationReconciliation.call(sources: sources)
    end
    assert_equal [ BigDecimal("5.5"), :tax_cents, -1 ], [ error.rate, error.field, error.difference ]
  end

  test "rejects duplicate, incomplete or different-currency sources" do
    first = source(1, 100, "20")
    duplicate = source("1", 200, "20")
    assert_equal :duplicate_source, assert_raises(FiscalPreparationReconciliation::Invalid) {
      FiscalPreparationReconciliation.call(sources: [ first, duplicate ])
    }.code
    assert_equal :invalid_totals, assert_raises(FiscalPreparationReconciliation::Invalid) {
      FiscalPreparationReconciliation.call(sources: [ first.merge(totals: nil) ])
    }.code
    assert_equal :currency_mismatch, assert_raises(FiscalPreparationReconciliation::Invalid) {
      FiscalPreparationReconciliation.call(sources: [ first, source(2, 100, "20").merge(currency: "USD") ])
    }.code
  end

  test "identifies the source containing incomplete tax metadata" do
    document = source(7, 100, "20")
    document[:entries][0][:tax_rate_percent] = nil
    error = assert_raises(FiscalPreparationReconciliation::Invalid) do
      FiscalPreparationReconciliation.call(sources: [ document ])
    end
    assert_equal [ :invalid_rate, 7, 0 ], [ error.code, error.source_id, error.cause.index ]
  end
end
