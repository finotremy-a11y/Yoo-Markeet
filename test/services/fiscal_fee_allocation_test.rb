require "test_helper"

class FiscalFeeAllocationTest < ActiveSupport::TestCase
  def entry(rate, net, gross: nil, treatment: "taxable", reference: nil)
    { tax_rate_percent: BigDecimal(rate), net_ht_cents: net, gross_ht_cents: gross,
      tax_treatment: treatment, tax_legal_reference: reference }
  end

  def shares(result)
    result.fetch(:rates).to_h { |row| [ row.fetch(:tax_rate_percent).to_s("F"), row.fetch(:fee_ht_cents) ] }
  end

  test "uses largest remainders with base then rate tie breakers" do
    result = FiscalFeeAllocation.call(fee_cents: 2, entries: [
      entry("5", 100), entry("10", 100), entry("20", 100), entry("0", 100, reference: "ref")
    ])
    assert_equal :net, result.fetch(:method)
    assert_equal({ "0.0" => 0, "5.0" => 0, "10.0" => 1, "20.0" => 1 }, shares(result))

    result = FiscalFeeAllocation.call(fee_cents: 1, entries: [ entry("5", 1), entry("20", 3) ])
    assert_equal({ "5.0" => 0, "20.0" => 1 }, shares(result))
    result = FiscalFeeAllocation.call(fee_cents: 2, entries: [ entry("5", 1), entry("20", 3) ])
    assert_equal({ "5.0" => 0, "20.0" => 2 }, shares(result))
  end

  test "uses the single product rate for zero net bases" do
    result = FiscalFeeAllocation.call(fee_cents: 100, entries: [ entry("5.5", 0), entry("5.5", 0) ])
    assert_equal :single_rate, result.fetch(:method)
    assert_equal({ "5.5" => 100 }, shares(result))
  end

  test "uses gross bases when multiple net bases are zero" do
    result = FiscalFeeAllocation.call(fee_cents: 5, entries: [
      entry("5.5", 0, gross: 100), entry("20", 0, gross: 300)
    ])
    assert_equal :gross, result.fetch(:method)
    assert_equal({ "5.5" => 1, "20.0" => 4 }, shares(result))
  end

  test "refuses unallocatable fees when all gross bases are zero" do
    entries = [
      entry("5.5", 0, gross: 0), entry("10", 0, gross: 0)
    ]
    error = assert_raises(FiscalFeeAllocation::Invalid) { FiscalFeeAllocation.call(fee_cents: 10, entries:) }
    assert_equal :zero_fee_allocation_bases, error.code
    result = FiscalFeeAllocation.call(fee_cents: 0, entries:)
    assert_equal({ "5.5" => 0, "10.0" => 0 }, shares(result))
    error = assert_raises(FiscalFeeAllocation::Invalid) do
      FiscalFeeAllocation.call(fee_cents: 10, entries: [ entries.first.merge(tax_rate_percent: nil), entries.last ])
    end
    assert_equal :invalid_rate, error.code
  end

  test "does not infer unknown gross bases or fiscal qualifications" do
    error = assert_raises(FiscalFeeAllocation::Invalid) do
      FiscalFeeAllocation.call(fee_cents: 1, entries: [ entry("5.5", 0), entry("20", 0, gross: 0) ])
    end
    assert_equal :missing_gross_base, error.code
    result = FiscalFeeAllocation.call(fee_cents: 1, entries: [
      entry("0", 100, treatment: "taxable", reference: "A"),
      entry("0", 100, treatment: "exempt", reference: "B")
    ])
    row = result.fetch(:rates).first
    assert row.fetch(:qualification_required)
    assert_equal %w[taxable exempt], row.fetch(:qualifications).map { |q| q.fetch(:tax_treatment) }
  end

  test "rejects inexact amounts and invalid or missing tax data" do
    assert_raises(FiscalFeeAllocation::Invalid) { FiscalFeeAllocation.call(fee_cents: 1.0, entries: [ entry("20", 1) ]) }
    assert_raises(FiscalFeeAllocation::Invalid) { FiscalFeeAllocation.call(fee_cents: 1, entries: []) }
    assert_raises(FiscalFeeAllocation::Invalid) { FiscalFeeAllocation.call(fee_cents: 1, entries: [ entry("0", 1) ]) }
    assert_raises(FiscalFeeAllocation::Invalid) { FiscalFeeAllocation.call(fee_cents: 1, entries: [ entry("20", 2, gross: 1) ]) }
    assert_raises(FiscalFeeAllocation::Invalid) { FiscalFeeAllocation.call(fee_cents: 1, entries: [ entry("20", -1) ]) }
  end

  test "always preserves the fee total for varying integer bases" do
    (0..20).each do |fee|
      [ [ 0, 1, 2 ], [ 1, 1, 1 ], [ 5, 11, 37 ] ].each do |bases|
        result = FiscalFeeAllocation.call(fee_cents: fee,
          entries: bases.zip(%w[5 10 20]).map { |base, rate| entry(rate, base) })
        assert_equal fee, shares(result).values.sum
      end
    end
  end
end
