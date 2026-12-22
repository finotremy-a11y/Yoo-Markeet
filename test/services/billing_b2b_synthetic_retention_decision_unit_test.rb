require "minitest/autorun"
require_relative "../../app/services/billing_b2b_synthetic_retention_decision"

class BillingB2bSyntheticRetentionDecisionUnitTest < Minitest::Test
  def test_retains_until_the_latest_linked_closure_reaches_ten_years
    closures = [ Date.new(2027, 12, 31), Date.new(2029, 6, 30) ]
    result = BillingB2bSyntheticRetentionDecision.call(held: false, confirmed_closures: closures, today: Date.new(2039, 6, 29))

    assert_equal :retain, result.status
    assert_equal Date.new(2039, 6, 30), result.minimum_retention_until
  end

  def test_expiry_requests_review_not_purge
    result = BillingB2bSyntheticRetentionDecision.call(
      held: false, confirmed_closures: [ Date.new(2028, 2, 29) ], today: Date.new(2038, 2, 28)
    )

    assert_equal :review_due, result.status
    assert_equal Date.new(2038, 2, 28), result.minimum_retention_until
  end

  def test_hold_overrides_expiry
    result = BillingB2bSyntheticRetentionDecision.call(
      held: true, confirmed_closures: [ Date.new(2020, 1, 1) ], today: Date.new(2040, 1, 1)
    )
    assert_equal :held, result.status
  end

  def test_unknown_or_incomplete_closures_never_authorize_review
    [ nil, [], [ nil ], [ Date.new(2020, 1, 1), nil ], [ "2020-01-01" ] ].each do |closures|
      result = BillingB2bSyntheticRetentionDecision.call(held: false, confirmed_closures: closures, today: Date.new(2040, 1, 1))
      assert_equal :unknown, result.status
    end
  end
end
