require "minitest/autorun"
require_relative "../../app/services/billing_fresh_produce_due_date"

class BillingFreshProduceDueDateUnitTest < Minitest::Test
  def delivery(id, date, contract: :none)
    { note_id: id, delivered_on: Date.iso8601(date), contract_due_on: contract }
  end

  def test_calculates_each_decade_and_the_earliest_monthly_deadline
    result = BillingFreshProduceDueDate.call(deliveries: [
      delivery(1, "2026-12-10"), delivery(2, "2026-12-17"), delivery(3, "2026-12-27")
    ])

    assert_equal Date.new(2027, 1, 9), result.due_on
    assert_equal [ Date.new(2027, 1, 9), Date.new(2027, 1, 19), Date.new(2027, 1, 30) ],
      result.deadlines.map(&:legal_due_on)
    assert_equal [ 1, 2, 3 ], result.deadlines.map(&:note_id)
  end

  def test_uses_calendar_month_ends_including_leap_years
    cases = {
      "2027-02-01" => "2027-03-12", "2027-02-10" => "2027-03-12",
      "2027-02-11" => "2027-03-22", "2027-02-20" => "2027-03-22",
      "2027-02-21" => "2027-03-30", "2027-02-28" => "2027-03-30",
      "2028-02-29" => "2028-03-30", "2026-04-30" => "2026-05-30",
      "2026-12-31" => "2027-01-30"
    }

    cases.each do |delivered_on, expected|
      result = BillingFreshProduceDueDate.call(deliveries: [ delivery(1, delivered_on) ])
      assert_equal Date.iso8601(expected), result.due_on, delivered_on
    end
  end

  def test_uses_a_shorter_contract_but_never_a_later_one
    result = BillingFreshProduceDueDate.call(deliveries: [
      delivery(1, "2026-12-10", contract: Date.new(2027, 2, 1)),
      delivery(2, "2026-12-17", contract: Date.new(2026, 12, 31))
    ])

    assert_equal Date.new(2026, 12, 31), result.due_on
    assert_equal Date.new(2027, 1, 9), result.deadlines.first.due_on
    assert_equal Date.new(2026, 12, 31), result.deadlines.last.contract_due_on
    assert_equal Date.new(2027, 1, 19), result.deadlines.last.legal_due_on
  end

  def test_calculates_a_past_deadline_without_blocking_or_changing_it
    result = BillingFreshProduceDueDate.call(deliveries: [ delivery(1, "2020-01-01") ])

    assert_equal Date.new(2020, 2, 9), result.due_on
  end

  def test_rejects_unknown_conditions_and_invalid_deliveries
    invalid_cases = [
      [ [], :missing_deliveries ],
      [ [ nil ], :invalid_delivery ],
      [ [ delivery(0, "2026-12-10") ], :invalid_note_id ],
      [ [ delivery(1, "2026-12-10"), delivery(1, "2026-12-17") ], :duplicate_note ],
      [ [ delivery(1, "2026-12-10").merge(delivered_on: nil) ], :invalid_delivery_date ],
      [ [ delivery(1, "2026-12-10").merge(delivered_on: DateTime.iso8601("2026-12-10T12:00:00Z")) ], :invalid_delivery_date ],
      [ [ delivery(1, "2026-12-10"), delivery(2, "2027-01-01") ], :different_month ],
      [ [ delivery(1, "2026-12-10").except(:contract_due_on) ], :unknown_contract_due_date ],
      [ [ delivery(1, "2026-12-10", contract: nil) ], :unknown_contract_due_date ]
    ]

    invalid_cases.each do |deliveries, code|
      error = assert_raises(BillingFreshProduceDueDate::Invalid) do
        BillingFreshProduceDueDate.call(deliveries:)
      end
      assert_equal code, error.code
    end
  end
end
