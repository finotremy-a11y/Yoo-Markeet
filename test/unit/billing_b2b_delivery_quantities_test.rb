require "minitest/autorun"
require_relative "../../lib/billing_b2b_delivery_quantities"

class BillingB2bDeliveryQuantitiesTest < Minitest::Test
  def test_complete_quantities_are_compared_exactly_independent_of_order_and_decimal_format
    ordered = [ { order_item_id: 1, quantity: BigDecimal("2.125") }, { order_item_id: 2, quantity: 1 } ]
    accepted = [ { order_item_id: 2, quantity: "1.000" }, { order_item_id: 1, quantity: "2.125" } ]

    assert_equal [ { order_item_id: 1, quantity: "2.125" }, { order_item_id: 2, quantity: "1.0" } ],
      BillingB2bDeliveryQuantities.validate_complete!(ordered:, accepted:)
  end

  def test_rejects_missing_extra_duplicate_or_different_lines
    ordered = [ { order_item_id: 1, quantity: "2" }, { order_item_id: 2, quantity: "1" } ]
    invalid_sets = [
      [ ordered.first ],
      ordered + [ { order_item_id: 3, quantity: "1" } ],
      [ ordered.first, ordered.first ],
      [ ordered.first.merge(quantity: "1.999"), ordered.last ],
      [ ordered.first.merge(quantity: "2.001"), ordered.last ],
      [ ordered.first, { order_item_id: 3, quantity: "1" } ]
    ]

    invalid_sets.each do |accepted|
      assert_raises(BillingB2bDeliveryQuantities::Invalid) do
        BillingB2bDeliveryQuantities.validate_complete!(ordered:, accepted:)
      end
    end
  end

  def test_rejects_floats_invalid_precision_nonfinite_values_and_malformed_lines
    [ 1.0, "0", "-1", "1.0000", "NaN", "Infinity", "1000000000", nil ].each do |quantity|
      assert_raises(BillingB2bDeliveryQuantities::Invalid) do
        BillingB2bDeliveryQuantities.normalize!([ { order_item_id: 1, quantity: } ])
      end
    end
    [ [], [ { order_item_id: 0, quantity: "1" } ],
      [ { order_item_id: 1, quantity: "1", other: true } ],
      [ { "order_item_id" => 1, "quantity" => "1" } ] ].each do |lines|
      assert_raises(BillingB2bDeliveryQuantities::Invalid) { BillingB2bDeliveryQuantities.normalize!(lines) }
    end
  end
end
