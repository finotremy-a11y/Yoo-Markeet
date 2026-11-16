require "test_helper"

class FrenchBusinessDaysTest < ActiveSupport::TestCase
  test "counts Saturdays but not Sundays or metropolitan national holidays" do
    assert_equal Date.new(2026, 5, 2), FrenchBusinessDays.add(Date.new(2026, 4, 30), 1)
    assert_equal Date.new(2026, 5, 4), FrenchBusinessDays.add(Date.new(2026, 5, 2), 1)
    assert_equal Date.new(2026, 4, 7), FrenchBusinessDays.add(Date.new(2026, 4, 4), 1)
    assert_equal Date.new(2026, 5, 15), FrenchBusinessDays.add(Date.new(2026, 5, 13), 1)
    assert_equal Date.new(2026, 5, 26), FrenchBusinessDays.add(Date.new(2026, 5, 23), 1)
    assert_equal Date.new(2027, 1, 2), FrenchBusinessDays.add(Date.new(2026, 12, 31), 1)
  end

  test "rejects negative durations and preserves the date for zero" do
    day = Date.new(2026, 11, 12)
    assert_equal day, FrenchBusinessDays.add(day, 0)
    assert_raises(ArgumentError) { FrenchBusinessDays.add(day, -1) }
  end
end
