require "test_helper"

class FiscalTtcConversionTest < ActiveSupport::TestCase
  test "converts exact TTC amounts without floating point" do
    assert_equal({ base_cents: 100, tax_cents: 20, total_cents: 120 },
      FiscalTtcConversion.call(amount_cents: 120, tax_rate_percent: BigDecimal("20"), tax_treatment: "taxable"))
    assert_equal({ base_cents: 100, tax_cents: 6, total_cents: 106 },
      FiscalTtcConversion.call(amount_cents: 106, tax_rate_percent: BigDecimal("5.5"), tax_treatment: "taxable"))
  end

  test "exposes an unreconstructible TTC difference" do
    error = assert_raises(FiscalTtcConversion::Unreconstructible) do
      FiscalTtcConversion.call(amount_cents: 3, tax_rate_percent: BigDecimal("20"), tax_treatment: "taxable")
    end
    assert_equal [ 3, 4, 1 ], [ error.announced_cents, error.reconstructed_cents, error.difference_cents ]
  end

  test "treats signed amounts symmetrically" do
    assert_equal({ base_cents: -100, tax_cents: -20, total_cents: -120 },
      FiscalTtcConversion.call(amount_cents: -120, tax_rate_percent: BigDecimal("20"), tax_treatment: "taxable"))
    error = assert_raises(FiscalTtcConversion::Unreconstructible) do
      FiscalTtcConversion.call(amount_cents: -3, tax_rate_percent: BigDecimal("20"), tax_treatment: "taxable")
    end
    assert_equal [ -3, -4, -1 ], [ error.announced_cents, error.reconstructed_cents, error.difference_cents ]
  end

  test "rejects floating point and unsupported rates" do
    assert_raises(FiscalTtcConversion::Invalid) do
      FiscalTtcConversion.call(amount_cents: 1.0, tax_rate_percent: BigDecimal("20"), tax_treatment: "taxable")
    end
    [ 20.0, BigDecimal("5.50001"), BigDecimal("101") ].each do |rate|
      assert_raises(FiscalTtcConversion::Invalid) do
        FiscalTtcConversion.call(amount_cents: 120, tax_rate_percent: rate, tax_treatment: "taxable")
      end
    end
  end

  test "requires a qualified and referenced zero rate" do
    assert_raises(FiscalTtcConversion::Invalid) do
      FiscalTtcConversion.call(amount_cents: 100, tax_rate_percent: BigDecimal("0"), tax_treatment: "exempt")
    end
    assert_equal({ base_cents: 100, tax_cents: 0, total_cents: 100 },
      FiscalTtcConversion.call(amount_cents: 100, tax_rate_percent: BigDecimal("0"),
        tax_treatment: "exempt", tax_legal_reference: "reference"))
  end
end
