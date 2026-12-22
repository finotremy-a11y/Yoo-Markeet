require "minitest/autorun"
require_relative "../../lib/billing_b2b_delivery_time"

class BillingB2bDeliveryTimeTest < Minitest::Test
  def test_preserves_original_offset_separately_from_the_utc_instant
    instant, offset = BillingB2bDeliveryTime.parse!("2026-03-29T01:45:12.123456+01:00")
    assert_equal "2026-03-29T00:45:12.123456Z", instant.iso8601(6)
    assert_equal 3600, offset
    assert_equal "2026-03-29T01:45:12.123456+01:00", instant.getlocal(offset).iso8601(6)

    instant, offset = BillingB2bDeliveryTime.parse!("2026-12-01T10:00:00-03:30")
    assert_equal "2026-12-01T13:30:00.000000Z", instant.iso8601(6)
    assert_equal(-12_600, offset)
  end

  def test_refuses_missing_or_invalid_offsets_and_invalid_dates
    [ "2026-01-01", "2026-01-01T10:00:00", "2026-02-29T00:00:00Z",
      "2026-01-01T24:00:00Z", "2026-01-01T00:00:60Z",
      "2026-01-01T00:00:00+14:01", "2026-01-01T00:00:00+01:60", "2026-01-01T00:00:00-00:00",
      "2026-01-01T00:00:00.0000001Z", nil ].each do |value|
      assert_raises(BillingB2bDeliveryTime::Invalid) { BillingB2bDeliveryTime.parse!(value) }
    end
  end
end
