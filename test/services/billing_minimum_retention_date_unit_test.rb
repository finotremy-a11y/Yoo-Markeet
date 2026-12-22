require "minitest/autorun"
require_relative "../../app/services/billing_minimum_retention_date"

class BillingMinimumRetentionDateUnitTest < Minitest::Test
  def test_calculates_ten_years_from_the_confirmed_closure
    result = BillingMinimumRetentionDate.call(confirmed_closed_on: Date.new(2027, 12, 31))

    assert_equal :known, result.status
    assert_equal Date.new(2037, 12, 31), result.minimum_retention_until
    assert_equal :not_evaluated, result.purge_authorization
  end

  def test_uses_the_provided_closure_date_without_assuming_the_end_of_december
    result = BillingMinimumRetentionDate.call(confirmed_closed_on: Date.new(2027, 6, 30))

    assert_equal Date.new(2037, 6, 30), result.minimum_retention_until
    assert_equal :not_evaluated, result.purge_authorization
  end

  def test_unknown_closure_never_authorizes_purge
    result = BillingMinimumRetentionDate.call(confirmed_closed_on: nil)

    assert_equal :unknown_closure, result.status
    assert_nil result.minimum_retention_until
    assert_equal :not_authorized, result.purge_authorization
  end

  def test_rejects_non_date_inputs
    [ "2027-12-31", false, DateTime.new(2027, 12, 31), Time.utc(2027, 12, 31) ].each do |date|
      assert_raises(ArgumentError) { BillingMinimumRetentionDate.call(confirmed_closed_on: date) }
    end
  end
end
