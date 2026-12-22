require "minitest/autorun"
require_relative "../../app/services/billing_minimum_retention_date"

class BillingLinkedRetentionDateUnitTest < Minitest::Test
  def test_uses_the_latest_minimum_date_for_the_supplied_pieces
    result = BillingMinimumRetentionDate.for_linked_closures(confirmed_closures: [
      Date.new(2029, 12, 31), Date.new(2027, 12, 31), Date.new(2027, 12, 31)
    ])

    assert_equal :known, result.status
    assert_equal Date.new(2039, 12, 31), result.minimum_retention_until
    assert_equal :not_evaluated, result.purge_authorization
  end

  def test_an_unknown_closure_never_authorizes_purge
    [ [ nil, Date.new(2027, 12, 31) ], [ Date.new(2027, 12, 31), nil ] ].each do |closures|
      result = BillingMinimumRetentionDate.for_linked_closures(confirmed_closures: closures)

      assert_equal :unknown_closure, result.status
      assert_nil result.minimum_retention_until
      assert_equal :not_authorized, result.purge_authorization
    end
  end

  def test_refuses_missing_or_invalid_closures
    [ nil, [], "2027-12-31", [ nil, "2027-12-31" ] ].each do |closures|
      assert_raises(ArgumentError) do
        BillingMinimumRetentionDate.for_linked_closures(confirmed_closures: closures)
      end
    end
  end
end
