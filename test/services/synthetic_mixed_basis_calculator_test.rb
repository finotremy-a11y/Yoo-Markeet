require "minitest/autorun"
require_relative "../test_helpers/synthetic_mixed_basis_calculator"

class SyntheticMixedBasisCalculatorTest < Minitest::Test
  def line(id, amount, basis, rate, quantity: "1", unit: amount, discount: 0, treatment: "taxable", reference: nil, index: nil)
    { id: id, order_index: index || id.bytes.reduce(0) { |value, byte| value * 256 + byte },
      quantity: quantity, unit_cents: unit, discount_unit_cents: discount, amount_cents: amount,
      basis: basis, tax_rate_percent: BigDecimal(rate), tax_treatment: treatment, tax_legal_reference: reference }
  end

  def fee(id, amount, basis, kind: "accessory")
    { id: id, order_index: id.bytes.reduce(0) { |value, byte| value * 256 + byte },
      amount_cents: amount, basis: basis, kind: kind }
  end

  def source(id, lines, fees = [])
    { id: id, lines: lines, fees: fees }
  end

  def grouped_line(id, article:, amount:, position:, basis: "ttc", unit: amount.abs, discount: 0,
      quantity: amount.negative? ? "-1" : "1", rate: "20", date: "2026-12-21")
    { id: id, article_id: article, line_position: position, quantity: quantity,
      unit_cents: unit, discount_unit_cents: discount, amount_cents: amount, basis: basis,
      tax_rate_percent: BigDecimal(rate), tax_treatment: "taxable", tax_legal_reference: nil, delivery_date: date }
  end

  def grouped_fee(id, amount:, basis:, position:, line_ids:, kind: "accessory")
    { id: id, amount_cents: amount, basis: basis, line_position: position, kind: kind, line_ids: line_ids }
  end

  def grouped_snapshot(lines, fees: [], fee_allocation_rule: SyntheticMixedBasisCalculator::FEE_ALLOCATION_RULE)
    SyntheticMixedBasisCalculator.diagnose_grouped_snapshot(lines: lines,
      rounding_rule: SyntheticMixedBasisCalculator::RECOMMENDED_ROUNDING_RULE,
      allocation_rule: SyntheticMixedBasisCalculator::RECOMMENDED_ALLOCATION_RULE, fees: fees, fee_allocation_rule:)
  end

  def calculate(*sources, rounding_mode:, allocation_rule: SyntheticMixedBasisCalculator::ALLOCATION_RULE,
      fee_allocation_rule: SyntheticMixedBasisCalculator::FEE_ALLOCATION_RULE)
    SyntheticMixedBasisCalculator.call(sources: sources, rounding_mode: rounding_mode,
      allocation_rule: allocation_rule, fee_allocation_rule: fee_allocation_rule)
  end

  def assert_invalid(code)
    assert_equal code, assert_raises(SyntheticMixedBasisCalculator::Invalid) { yield }.code
  end

  def test_mixed_contract_prices_are_converted_and_retained
    inputs = [ source("delivery", [ line("a", 10_000, "ht", "20"), line("b", 12_000, "ttc", "5.5") ]) ]
    before = Marshal.load(Marshal.dump(inputs))
    result = calculate(*inputs, rounding_mode: :ttc_guaranteed_a)
    assert_equal [ 21_374, 2_626, 24_000 ], result.fetch(:totals).values_at(:base_cents, :tax_cents, :total_cents)
    rows = result.fetch(:sources).first.fetch(:lines)
    assert_equal [ [ "ht", 10_000, 10_000, nil, 12_000 ], [ "ttc", 12_000, 11_374, nil, 12_000 ] ],
      rows.map { |row| row.values_at(:basis, :amount_cents, :base_cents, :tax_cents, :total_cents) }
    assert_equal before, inputs
  end

  def test_ttc_fees_are_allocated_before_converting_each_rate
    result = calculate(source("delivery", [ line("a", 10_000, "ht", "5.5"), line("b", 5_000, "ht", "20") ],
      [ fee("delivery-fee", 1_200, "ttc") ]), rounding_mode: :ttc_guaranteed_a)
    shares = result.fetch(:sources).first.fetch(:fees).first.fetch(:allocations)
    assert_equal [ [ 10_000, 800, 758, nil ], [ 5_000, 400, 333, nil ] ],
      shares.map { |row| row.values_at(:weight_ht_cents, :amount_cents, :base_cents, :tax_cents) }
    assert_equal [ 16_091, 1_659, 17_750 ], result.fetch(:totals).values_at(:base_cents, :tax_cents, :total_cents)
  end

  def test_ttc_fee_residual_remains_part_of_the_contract
    result = calculate(source("delivery", [ line("a", 10_000, "ht", "5.5"), line("b", 5_000, "ht", "20") ],
      [ fee("delivery-fee", 1_201, "ttc") ]), rounding_mode: :ttc_guaranteed_a)
    shares = result.fetch(:sources).first.fetch(:fees).first.fetch(:allocations)
    assert_equal [ [ 801, 1, 759, nil ], [ 400, 0, 333, nil ] ],
      shares.map { |row| row.values_at(:amount_cents, :residual_cents, :base_cents, :tax_cents) }
    assert_equal 1_201, shares.sum { |row| row.fetch(:total_cents) }
  end

  def test_converted_fee_shares_keep_each_contract_during_base_adjustment
    result = calculate(source("delivery", [ line("a", 100, "ht", "20") ],
      [ fee("fee1", 3, "ttc"), fee("fee2", 3, "ttc") ]), rounding_mode: :ttc_guaranteed_a)
    shares = result.fetch(:sources).first.fetch(:fees).map { |item| item.fetch(:allocations).first }
    assert_equal [ [ 3, 3, 0 ], [ 3, 2, -1 ] ],
      shares.map { |row| row.values_at(:amount_cents, :base_cents, :adjustment_cents) }
    assert_equal [ 105, 21, 126 ], result.fetch(:totals).values_at(:base_cents, :tax_cents, :total_cents)
  end

  def test_fractional_quantity_and_unit_discount_preserve_the_net_contract
    result = calculate(source("delivery", [
      line("a", 150, "ht", "20", quantity: "1.5", unit: 120, discount: 20)
    ]), rounding_mode: :ttc_guaranteed_a)
    row = result.fetch(:sources).first.fetch(:lines).first
    assert_equal [ "1.5", 120, 20, 150, 150, nil, 180 ],
      row.values_at(:quantity, :unit_cents, :discount_unit_cents, :amount_cents, :base_cents, :tax_cents, :total_cents)
    assert_invalid(:commercial_mismatch) do
      calculate(source("delivery", [ line("a", 151, "ht", "20", quantity: "1.5", unit: 120, discount: 20) ],
        ), rounding_mode: :ttc_guaranteed_a)
    end
  end

  def test_allocates_the_residual_by_weight_then_stable_rate
    a = line("a", 10_000, "ht", "5.5")
    b = line("b", 5_000, "ht", "20")
    order = [ a, b ]
    first = calculate(source("delivery", order, [ fee("fee", 1, "ht") ]), rounding_mode: :ttc_guaranteed_a)
    second = calculate(source("delivery", order.reverse, [ fee("fee", 1, "ht") ]), rounding_mode: :ttc_guaranteed_a)
    shares = ->(result) { result.fetch(:sources).first.fetch(:fees).first.fetch(:allocations) }
    assert_equal shares.call(first), shares.call(second)
    assert_equal [ [ 0, 1, 1 ], [ 0, 0, 0 ] ],
      shares.call(first).map { |row| row.values_at(:floor_cents, :residual_cents, :amount_cents) }

    tied = calculate(source("delivery", [ a, line("b", 10_000, "ht", "20") ], [ fee("fee", 1, "ht") ]),
      rounding_mode: :ttc_guaranteed_a)
    assert_equal [ 1, 0 ], shares.call(tied).map { |row| row.fetch(:amount_cents) }
  end

  def test_ten_euros_split_three_ways_preserves_the_residual_cent
    result = calculate(source("delivery", [
      line("a", 10_000, "ht", "5"), line("b", 10_000, "ht", "10"), line("c", 10_000, "ht", "20")
    ], [ fee("fee", 1_000, "ht") ]), rounding_mode: :ttc_guaranteed_a)
    shares = result.fetch(:sources).first.fetch(:fees).first.fetch(:allocations)
    assert_equal [ 334, 333, 333 ], shares.map { |row| row.fetch(:amount_cents) }
    assert_equal [ 1, 0, 0 ], shares.map { |row| row.fetch(:residual_cents) }
    assert_equal 1_000, shares.sum { |row| row.fetch(:amount_cents) }
  end

  def test_half_cent_tax_rounds_up
    result = calculate(source("delivery", [ line("a", 1, "ht", "50") ]), rounding_mode: :ttc_guaranteed_a)
    assert_equal [ 1, 1, 2 ], result.fetch(:totals).values_at(:base_cents, :tax_cents, :total_cents)
  end

  def test_mixed_bases_on_separate_deliveries_are_reconciled
    result = calculate(
      source("one", [ line("a", 10_000, "ht", "20") ]),
      source("two", [ line("b", 12_000, "ttc", "5.5") ]), rounding_mode: :ttc_guaranteed_a
    )
    assert_equal [ 21_374, 2_626, 24_000 ], result.fetch(:totals).values_at(:base_cents, :tax_cents, :total_cents)
    assert_equal [ "one", "two" ], result.fetch(:sources).map { |item| item.fetch(:id) }
  end

  def test_reconciles_one_euro_twenty_six_with_stable_last_converted_line
    lines = [ line("a", 100, "ht", "20"), line("b", 3, "ttc", "20"), line("c", 3, "ttc", "20") ]
    result = calculate(source("delivery", lines), rounding_mode: :ttc_guaranteed_a)
    rows = result.fetch(:sources).first.fetch(:lines).to_h { |row| [ row.fetch(:id), row ] }
    assert_equal [ 105, 21, 126 ], result.fetch(:totals).values_at(:base_cents, :tax_cents, :total_cents)
    assert_equal [ 100, 3, 2 ], %w[a b c].map { |id| rows.fetch(id).fetch(:base_cents) }
    assert_equal [ 0, 0, -1 ], %w[a b c].map { |id| rows.fetch(id).fetch(:adjustment_cents) }
    assert_equal [ Rational(100), Rational(5, 2), Rational(5, 2) ],
      %w[a b c].map { |id| rows.fetch(id).fetch(:exact_base_cents) }
    assert_equal %w[rate_group_only rate_group_only rate_group_only],
      %w[a b c].map { |id| rows.fetch(id).fetch(:tax_status) }
    assert_equal [ nil, nil, nil ], %w[a b c].map { |id| rows.fetch(id).fetch(:tax_cents) }
    assert_equal [ 100, 3, 3 ], lines.map { |item| item.fetch(:amount_cents) }
    assert_equal 1, result.fetch(:totals).fetch(:rates).size
    group = result.fetch(:totals).fetch(:rates).first
    assert_equal [ Rational(105), Rational(21), 106, -1, 105, 21, 126, 0 ],
      group.values_at(:exact_base_cents, :exact_tax_cents, :initial_base_cents, :adjustment_cents,
        :base_cents, :tax_cents, :target_ttc_cents, :final_difference_cents)
    assert_equal SyntheticMixedBasisCalculator::ALLOCATION_RULE, group.fetch(:allocation_rule)
    assert_equal [ 126, 0 ], result.fetch(:totals).values_at(:target_ttc_cents, :final_difference_cents)
    alternative = calculate(source("delivery", lines), rounding_mode: :ttc_guaranteed_b)
    assert_equal [ 105, 21, 126 ], alternative.fetch(:totals).values_at(:base_cents, :tax_cents, :total_cents)
    assert_equal [ 100, 2, 3 ], alternative.fetch(:sources).first.fetch(:lines).map { |row| row.fetch(:base_cents) }
    assert_equal [ 0, 0, 1 ], alternative.fetch(:sources).first.fetch(:lines).map { |row| row.fetch(:adjustment_cents) }
    reversed = calculate(source("delivery", lines.reverse), rounding_mode: :ttc_guaranteed_a).fetch(:sources).first.fetch(:lines)
    assert_equal rows.transform_values { |row| row.fetch(:base_cents) },
      reversed.to_h { |row| [ row.fetch(:id), row.fetch(:base_cents) ] }
    reversed_b = calculate(source("delivery", lines.reverse), rounding_mode: :ttc_guaranteed_b).fetch(:sources).first.fetch(:lines)
    assert_equal alternative.fetch(:sources).first.fetch(:lines).to_h { |row| [ row.fetch(:id), row.fetch(:base_cents) ] },
      reversed_b.to_h { |row| [ row.fetch(:id), row.fetch(:base_cents) ] }
  end

  def test_ttc_guaranteed_modes_preserve_one_euro_twenty_three_as_separate_variants
    inputs = source("delivery", [ line("a", 100, "ht", "20"), line("b", 3, "ttc", "20") ])
    before = Marshal.load(Marshal.dump(inputs))
    a = calculate(inputs, rounding_mode: :ttc_guaranteed_a)
    b = calculate(inputs, rounding_mode: :ttc_guaranteed_b)
    assert_equal [ 103, 20, 123 ], a.fetch(:totals).values_at(:base_cents, :tax_cents, :total_cents)
    assert_equal [ 102, 21, 123 ], b.fetch(:totals).values_at(:base_cents, :tax_cents, :total_cents)
    assert_equal [ Rational(205, 2), Rational(41, 2) ],
      a.fetch(:totals).fetch(:rates).first.values_at(:exact_base_cents, :exact_tax_cents)
    assert_equal [ 100, 2 ], b.fetch(:sources).first.fetch(:lines).map { |row| row.fetch(:base_cents) }
    assert_equal 0, b.fetch(:totals).fetch(:rates).first.fetch(:adjustment_cents)
    assert_equal before, inputs
    assert_raises(ArgumentError) { SyntheticMixedBasisCalculator.call(sources: [ inputs ]) }
    assert_invalid(:rounding_mode_required) do
      calculate(inputs, rounding_mode: :default)
    end
  end

  def test_ttc_conversion_modes_preserve_contract_and_round_symmetrically
    {
      ttc_guaranteed_a: [ 123, 103, 20 ],
      ttc_guaranteed_b: [ 123, 102, 21 ]
    }.each do |mode, (amount, expected_base, expected_tax)|
      positive = SyntheticMixedBasisCalculator.convert_amount(amount_cents: amount, basis: "ttc",
        tax_rate_percent: BigDecimal("20"), rounding_mode: mode)
      negative = SyntheticMixedBasisCalculator.convert_amount(amount_cents: -amount, basis: "ttc",
        tax_rate_percent: BigDecimal("20"), rounding_mode: mode)
      assert_equal [ expected_base, expected_tax, amount ],
        positive.values_at(:base_cents, :tax_cents, :total_cents)
      assert_equal positive.values_at(:exact_base_cents, :exact_tax_cents).map { |value| -value },
        negative.values_at(:exact_base_cents, :exact_tax_cents)
      assert_equal positive.values_at(:base_cents, :tax_cents, :total_cents).map { |value| -value },
        negative.values_at(:base_cents, :tax_cents, :total_cents)
      assert_equal(-positive.fetch(:adjustment_cents), negative.fetch(:adjustment_cents))
    end

    positive = SyntheticMixedBasisCalculator.convert_amount(amount_cents: 100, basis: "ht",
      tax_rate_percent: BigDecimal("20"), rounding_mode: :ttc_guaranteed_b)
    negative = SyntheticMixedBasisCalculator.convert_amount(amount_cents: -100, basis: "ht",
      tax_rate_percent: BigDecimal("20"), rounding_mode: :ttc_guaranteed_b)
    assert_equal positive.values_at(:base_cents, :tax_cents, :total_cents).map { |value| -value },
      negative.values_at(:base_cents, :tax_cents, :total_cents)

    %i[ttc_guaranteed_a ttc_guaranteed_b].each do |mode|
      positive = SyntheticMixedBasisCalculator.convert_amount(amount_cents: 1, basis: "ht",
        tax_rate_percent: BigDecimal("50"), rounding_mode: mode)
      negative = SyntheticMixedBasisCalculator.convert_amount(amount_cents: -1, basis: "ht",
        tax_rate_percent: BigDecimal("50"), rounding_mode: mode)
      assert_equal [ 1, 1, 2 ], positive.values_at(:base_cents, :tax_cents, :total_cents)
      assert_equal [ -1, -1, -2 ], negative.values_at(:base_cents, :tax_cents, :total_cents)
    end
  end

  def test_ttc_to_ht_conversions_match_exact_examples_in_both_modes
    expected = [ 11_374, 626, 12_000 ]
    %i[ttc_guaranteed_a ttc_guaranteed_b].each do |mode|
      result = SyntheticMixedBasisCalculator.convert_amount(amount_cents: 12_000, basis: "ttc",
        tax_rate_percent: BigDecimal("5.5"), rounding_mode: mode)
      assert_equal expected, result.values_at(:base_cents, :tax_cents, :total_cents)
      assert_equal Rational(12_000 * 1_000, 1_055), result.fetch(:exact_base_cents)
    end
  end

  def test_positive_residual_is_given_to_last_converted_line
    lines = %w[a b c].map { |id| line(id, 4, "ttc", "20") }
    result = calculate(source("delivery", lines), rounding_mode: :ttc_guaranteed_a)
    rows = result.fetch(:sources).first.fetch(:lines)
    assert_equal [ 3, 3, 4 ], rows.map { |row| row.fetch(:base_cents) }
    assert_equal [ 0, 0, 1 ], rows.map { |row| row.fetch(:adjustment_cents) }
    assert_equal [ 10, 2, 12 ], result.fetch(:totals).values_at(:base_cents, :tax_cents, :total_cents)
  end

  def test_group_rounding_margin_allows_adjustment_beyond_initial_drifts
    %i[ttc_guaranteed_a ttc_guaranteed_b].each do |mode|
      result = calculate(source("delivery", [ line("a", 4, "ttc", "20"), line("b", 4, "ttc", "20") ]),
        rounding_mode: mode)
      rate = result.fetch(:totals).fetch(:rates).first
      assert_equal [ 1, Rational(7, 6), 7, 1, 8 ],
        rate.values_at(:adjustment_cents, :residual_bound_cents, :base_cents, :tax_cents, :total_cents)
    end
  end

  def test_accountant_example_of_two_exact_2_4_cent_bases_and_its_negative
    [ 1, -1 ].each do |sign|
      entries = Array.new(2) { { amount_cents: 3 * sign, basis: "ttc" } }
      result = SyntheticMixedBasisCalculator.diagnose_rate_group(entries: entries,
        tax_rate_percent: BigDecimal("25"), rounding_mode: :ttc_guaranteed_a)
      assert_equal [ Rational(12 * sign, 5), Rational(12 * sign, 5) ],
        result.fetch(:entries).map { |entry| entry.fetch(:exact_base_cents) }
      assert_equal [ sign, Rational(13, 10), 5 * sign, 1 * sign, 6 * sign ],
        result.fetch(:rate).values_at(:adjustment_cents, :residual_bound_cents, :base_cents, :tax_cents, :total_cents)
    end
  end

  def test_even_mode_rounds_the_base_not_the_tax_at_both_half_cent_ties
    { 9 => [ 8, 1, 9 ], 123 => [ 102, 21, 123 ] }.each do |amount, expected|
      positive = SyntheticMixedBasisCalculator.convert_amount(amount_cents: amount, basis: "ttc",
        tax_rate_percent: BigDecimal("20"), rounding_mode: :ttc_guaranteed_b)
      negative = SyntheticMixedBasisCalculator.convert_amount(amount_cents: -amount, basis: "ttc",
        tax_rate_percent: BigDecimal("20"), rounding_mode: :ttc_guaranteed_b)
      assert_equal expected, positive.values_at(:base_cents, :tax_cents, :total_cents)
      assert_equal expected.map { |value| -value }, negative.values_at(:base_cents, :tax_cents, :total_cents)
    end
  end

  def test_recommended_half_up_is_symmetric_for_both_accountant_half_cent_examples
    { 123 => [ 103, 20, 123 ], 129 => [ 108, 21, 129 ] }.each do |amount, expected|
      [ 1, -1 ].each do |sign|
        result = SyntheticMixedBasisCalculator.convert_amount(amount_cents: amount * sign, basis: "ttc",
          tax_rate_percent: BigDecimal("20"), rounding_mode: :ttc_guaranteed_a)
        assert_equal expected.map { |value| value * sign }, result.values_at(:base_cents, :tax_cents, :total_cents)
      end
    end
  end

  def test_ttc_guaranteed_parity_tolerances_are_symmetric_at_their_boundaries
    {
      ttc_guaranteed_a: [ Rational(-1, 2), Rational(-3, 5), -1 ],
      ttc_guaranteed_b: [ Rational(1, 2), Rational(3, 5), 1 ]
    }.each do |mode, expected|
      [ 123, -123 ].each do |amount|
        result = SyntheticMixedBasisCalculator.diagnose_rate_group(entries: [ { amount_cents: amount, basis: "ttc" } ],
          tax_rate_percent: BigDecimal("20"), rounding_mode: mode).fetch(:rate)
        expected_tax = Rational(result.fetch(:base_cents), 5)
        rounded_tax = expected_tax.round(half: mode == :ttc_guaranteed_a ? :up : :even)
        errors = [ result.fetch(:tax_cents) - result.fetch(:exact_tax_cents),
          result.fetch(:tax_cents) - expected_tax, result.fetch(:tax_cents) - rounded_tax ]
        assert_equal amount.positive? ? expected : expected.map { |value| -value }, errors
      end
    end
  end

  def test_unreconciled_tax_and_unvalidated_one_hundred_percent_rate_are_refused
    %i[ttc_guaranteed_a ttc_guaranteed_b].each do |mode|
      [ 1, -1 ].each do |sign|
        entries = [ { amount_cents: sign, basis: "ht" }, { amount_cents: 3 * sign, basis: "ttc" } ]
        assert_invalid(:ambiguous_tax_rounding) do
          SyntheticMixedBasisCalculator.diagnose_rate_group(entries: entries,
            tax_rate_percent: BigDecimal("20"), rounding_mode: mode)
        end
      end
      assert_invalid(:unsupported_tax_tolerance) do
        SyntheticMixedBasisCalculator.diagnose_rate_group(entries: [ { amount_cents: 100, basis: "ttc" } ],
          tax_rate_percent: BigDecimal("100"), rounding_mode: mode)
      end
    end
  end

  def test_signed_negative_residuals_and_group_parity_are_diagnostic_only
    entries = [ { amount_cents: 100, basis: "ht" }, { amount_cents: -3, basis: "ttc" },
      { amount_cents: -3, basis: "ttc" } ]
    { ttc_guaranteed_a: [ -1, Rational(-1, 2), 1 ],
      ttc_guaranteed_b: [ 1, Rational(1, 2), -1 ] }.each do |mode, (initial_difference, drift, adjustment)|
      result = SyntheticMixedBasisCalculator.diagnose_rate_group(entries: entries,
        tax_rate_percent: BigDecimal("20"), rounding_mode: mode)
      rate = result.fetch(:rate)
      assert_equal [ 95, 19, 114 ], rate.values_at(:base_cents, :tax_cents, :total_cents)
      assert_equal 95 + initial_difference, rate.fetch(:initial_base_cents)
      assert_equal adjustment, rate.fetch(:adjustment_cents)
      assert_equal [ Rational(0), drift, drift ], result.fetch(:entries).map { |row| row.fetch(:rounding_residual_cents) }
      assert_equal Rational(3, 2), rate.fetch(:residual_bound_cents)
    end
  end

  def test_positive_and_negative_ttc_lines_cancel_under_both_rounding_modes
    entries = [ { amount_cents: 100, basis: "ht" }, { amount_cents: 3, basis: "ttc" },
      { amount_cents: -3, basis: "ttc" } ]
    %i[ttc_guaranteed_a ttc_guaranteed_b].each do |mode|
      result = SyntheticMixedBasisCalculator.diagnose_rate_group(entries: entries,
        tax_rate_percent: BigDecimal("20"), rounding_mode: mode)
      assert_equal [ 100, 20, 120, 0 ],
        result.fetch(:rate).values_at(:base_cents, :tax_cents, :total_cents, :adjustment_cents)
      residuals = result.fetch(:entries).map { |entry| entry.fetch(:rounding_residual_cents) }
      assert_equal(-residuals.fetch(1), residuals.fetch(2))
    end
  end

  def test_signed_allocation_adjusts_only_eligible_converted_lines_in_both_modes
    entries = [ { amount_cents: 100, basis: "ht", order_index: 1 },
      { amount_cents: -3, basis: "ttc", order_index: 2 },
      { amount_cents: -3, basis: "ttc", order_index: 3 } ]
    before = Marshal.load(Marshal.dump(entries))
    {
      ttc_guaranteed_a: [ [ 100, -3, -2 ], [ 0, 0, 1 ] ],
      ttc_guaranteed_b: [ [ 100, -2, -3 ], [ 0, 0, -1 ] ]
    }.each do |mode, (bases, adjustments)|
      result = SyntheticMixedBasisCalculator.diagnose_signed_allocation(entries: entries,
        tax_rate_percent: BigDecimal("20"), rounding_mode: mode,
        allocation_rule: SyntheticMixedBasisCalculator::ALLOCATION_RULE)
      assert_equal bases, result.fetch(:entries).map { |row| row.fetch(:base_cents) }
      assert_equal adjustments, result.fetch(:entries).map { |row| row.fetch(:adjustment_cents) }
      assert_equal [ 95, 19, 114 ], result.fetch(:rate).values_at(:base_cents, :tax_cents, :total_cents)
      reversed = SyntheticMixedBasisCalculator.diagnose_signed_allocation(entries: entries.reverse,
        tax_rate_percent: BigDecimal("20"), rounding_mode: mode,
        allocation_rule: SyntheticMixedBasisCalculator::ALLOCATION_RULE)
      assert_equal result.fetch(:entries).to_h { |row| [ row.fetch(:order_index), row.fetch(:base_cents) ] },
        reversed.fetch(:entries).to_h { |row| [ row.fetch(:order_index), row.fetch(:base_cents) ] }
    end
    assert_equal before, entries
  end

  def test_signed_allocation_can_reach_zero_but_guard_refuses_a_sign_reversal
    %i[ttc_guaranteed_a ttc_guaranteed_b].each do |mode|
      [ 1, -1 ].each do |sign|
        entries = [ 1, 2 ].map { |index| { amount_cents: sign, basis: "ttc", order_index: index } }
        result = SyntheticMixedBasisCalculator.diagnose_signed_allocation(entries: entries,
          tax_rate_percent: BigDecimal("50"), rounding_mode: mode,
          allocation_rule: SyntheticMixedBasisCalculator::ALLOCATION_RULE)
        assert_equal [ sign, 0 ], result.fetch(:entries).map { |row| row.fetch(:base_cents) }
        assert_equal [ 0, -sign ], result.fetch(:entries).map { |row| row.fetch(:adjustment_cents) }
      end
    end

    [ [ -1, 1, 2 ], [ 1, -1, -2 ], [ 0, 1, 1 ] ].each do |amount, base, adjustment|
      error = assert_raises(SyntheticMixedBasisCalculator::Invalid) do
        SyntheticMixedBasisCalculator.send(:validate_adjusted_sign!, amount: amount, base: base, adjustment: adjustment)
      end
      assert_equal :rounding_sign_inversion, error.code
      assert_equal({ amount_cents: amount, adjusted_base_cents: base, adjustment_cents: adjustment }, error.details)
    end
  end

  def test_signed_allocation_requires_explicit_mode_and_rule_when_needed
    entries = [ 1, 2 ].map { |index| { amount_cents: -1, basis: "ttc", order_index: index } }
    error = assert_raises(SyntheticMixedBasisCalculator::Invalid) do
      SyntheticMixedBasisCalculator.diagnose_signed_allocation(entries: entries, tax_rate_percent: BigDecimal("50"),
        rounding_mode: :ttc_guaranteed_a, allocation_rule: nil)
    end
    assert_equal :allocation_rule_required, error.code
    assert_equal({ adjustment_cents: 1 }, error.details)
    assert_raises(ArgumentError) do
      SyntheticMixedBasisCalculator.diagnose_signed_allocation(entries: entries, tax_rate_percent: BigDecimal("50"))
    end
    assert_invalid(:invalid_allocation_rule) do
      SyntheticMixedBasisCalculator.diagnose_signed_allocation(entries: entries, tax_rate_percent: BigDecimal("50"),
        rounding_mode: :ttc_guaranteed_a, allocation_rule: :unknown)
    end
  end

  def test_recommended_grouping_combines_identical_lines_before_rounding
    inputs = [ grouped_line("a", article: "product", amount: 3, position: 1),
      grouped_line("b", article: "product", amount: 3, position: 2),
      grouped_line("c", article: "other", amount: 100, position: 3, basis: "ht") ]
    before = Marshal.load(Marshal.dump(inputs))
    snapshot = grouped_snapshot(inputs)
    groups = snapshot.fetch(:sources).first.fetch(:lines)
    product = groups.find { |row| row.fetch(:article_id) == "product" }
    assert_equal [ BigDecimal("2"), 6, 5, 0, 5 ],
      product.values_at(:quantity, :amount_cents, :initial_base_cents, :adjustment_cents, :base_cents)
    assert_equal %w[a b], product.fetch(:members).map { |member| member.fetch(:id) }
    assert_equal [ 105, 21, 126 ], snapshot.fetch(:totals).values_at(:base_cents, :tax_cents, :total_cents)
    assert_equal "synthetic_grouped_study_v2", snapshot.fetch(:version)
    assert_equal SyntheticMixedBasisCalculator::RECOMMENDED_ROUNDING_RULE, snapshot.fetch(:rounding_rule_version)
    assert_equal SyntheticMixedBasisCalculator::RECOMMENDED_ROUNDING_RULE, product.fetch(:rounding_rule_version)
    assert_equal before, inputs
    assert_equal snapshot, grouped_snapshot(inputs.reverse)
    negative = [ grouped_line("a", article: "product", amount: -3, position: 1),
      grouped_line("b", article: "product", amount: -3, position: 2) ]
    negative_snapshot = grouped_snapshot(negative)
    negative_group = negative_snapshot.fetch(:sources).first.fetch(:lines).first
    assert_equal [ -6, -5, 0 ], negative_group.values_at(:amount_cents, :base_cents, :adjustment_cents)
    assert_equal [ -5, -1, -6 ], negative_snapshot.fetch(:totals).values_at(:base_cents, :tax_cents, :total_cents)
  end

  def test_grouping_keeps_distinct_dates_prices_discounts_bases_and_opposite_signs
    base = grouped_line("a", article: "product", amount: 3, position: 1)
    alternatives = [
      grouped_line("b", article: "other", amount: 3, position: 2),
      grouped_line("b", article: "product", amount: 3, position: 2, date: "2026-12-22"),
      grouped_line("b", article: "product", amount: 4, position: 2),
      grouped_line("b", article: "product", amount: 3, position: 2, unit: 4, discount: 1),
      grouped_line("b", article: "product", amount: 3, position: 2, basis: "ht"),
      grouped_line("b", article: "product", amount: -3, position: 2)
    ]
    alternatives.each do |other|
      snapshot = grouped_snapshot([ base, other ])
      assert_equal 2, snapshot.fetch(:sources).first.fetch(:lines).size
    end
    different_rates = grouped_snapshot([ base, grouped_line("b", article: "product", amount: 3, position: 2, rate: "10") ])
    assert_equal 2, different_rates.fetch(:sources).first.fetch(:lines).size
    assert_equal 2, different_rates.fetch(:totals).fetch(:rates).size
  end

  def test_grouping_refuses_contract_changes_ambiguous_positions_and_fiscal_qualification
    fractional = [ "a", "b" ].each_with_index.map do |id, index|
      grouped_line(id, article: "product", amount: 1, position: index, unit: 1, quantity: "0.5")
    end
    error = assert_raises(SyntheticMixedBasisCalculator::Invalid) { grouped_snapshot(fractional) }
    assert_equal :grouped_contract_mismatch, error.code
    assert_equal({ amount_cents: 2, grouped_amount_cents: 1 }, error.details)
    a = grouped_line("a", article: "one", amount: 3, position: 1)
    b = grouped_line("b", article: "two", amount: 3, position: nil)
    assert_invalid(:invalid_order_index) { grouped_snapshot([ a, b ]) }
    assert_invalid(:duplicate_order_index) { grouped_snapshot([ a, b.merge(line_position: 1) ]) }
    assert_invalid(:ambiguous_tax_qualification) do
      grouped_snapshot([ a, b.merge(line_position: 2, tax_legal_reference: "different") ])
    end
    assert_invalid(:invalid_delivery_date) { grouped_snapshot([ a.merge(delivery_date: "2026-02-30") ]) }
    assert_raises(ArgumentError) { SyntheticMixedBasisCalculator.diagnose_grouped_snapshot(lines: [ a ]) }
    assert_invalid(:rounding_mode_required) do
      SyntheticMixedBasisCalculator.diagnose_grouped_snapshot(lines: [ a ], rounding_rule: :ttc_guaranteed_b,
        allocation_rule: SyntheticMixedBasisCalculator::RECOMMENDED_ALLOCATION_RULE)
    end
  end

  def test_recommended_tie_break_prefers_larger_exact_base_then_position
    [ 1, -1 ].each do |sign|
      inputs = [ grouped_line("small", article: "small", amount: 3 * sign, position: 9),
        grouped_line("large", article: "large", amount: 9 * sign, position: 1) ]
      rows = grouped_snapshot(inputs).fetch(:sources).first.fetch(:lines).to_h { |row| [ row.fetch(:id), row ] }
      assert_equal [ 0, -sign ], %w[small large].map { |id| rows.fetch(id).fetch(:adjustment_cents) }
      assert_equal [ Rational(5 * sign, 2), Rational(15 * sign, 2) ],
        %w[small large].map { |id| rows.fetch(id).fetch(:exact_base_cents) }
      assert_equal grouped_snapshot(inputs), grouped_snapshot(inputs.reverse)
    end
    tied = [ grouped_line("a", article: "one", amount: 3, position: 1),
      grouped_line("b", article: "two", amount: 3, position: 2) ]
    rows = grouped_snapshot(tied).fetch(:sources).first.fetch(:lines).to_h { |row| [ row.fetch(:id), row ] }
    assert_equal [ 0, -1 ], %w[a b].map { |id| rows.fetch(id).fetch(:adjustment_cents) }
  end

  def test_stronger_directional_residual_precedes_a_larger_exact_base
    [ 1, -1 ].each do |sign|
      lines = [ grouped_line("strong", article: "one", amount: sign * 3, position: 1),
        grouped_line("large", article: "two", amount: sign * 14, position: 9) ]
      rows = grouped_snapshot(lines).fetch(:sources).first.fetch(:lines).to_h { |row| [ row.fetch(:id), row ] }
      assert_equal [ -sign, 0 ], %w[strong large].map { |id| rows.fetch(id).fetch(:adjustment_cents) }
      assert_operator rows.fetch("large").fetch(:exact_base_cents).abs, :>, rows.fetch("strong").fetch(:exact_base_cents).abs
    end
  end

  def test_preview_without_positions_uses_stable_lexical_key_only_for_ties
    lines = [ grouped_line("z", article: "one", amount: 3, position: nil),
      grouped_line("a", article: "two", amount: 3, position: nil) ]
    snapshot = grouped_snapshot(lines)
    rows = snapshot.fetch(:sources).first.fetch(:lines).to_h { |row| [ row.fetch(:id), row ] }
    assert_equal [ -1, 0 ], %w[a z].map { |id| rows.fetch(id).fetch(:adjustment_cents) }
    assert_nil rows.fetch("a").fetch(:line_position)
    assert_equal snapshot, grouped_snapshot(lines.reverse)
  end

  def test_recommended_allocation_moves_at_most_one_cent_per_distinct_line
    [ 1, -1 ].each do |sign|
      lines = 4.times.map do |index|
        grouped_line("line#{index}", article: "article#{index}", amount: sign * 3, position: index)
      end
      rows = grouped_snapshot(lines).fetch(:sources).first.fetch(:lines)
      assert_equal [ 0, 0, -sign, -sign ], rows.map { |row| row.fetch(:adjustment_cents) }
      assert rows.all? { |row| row.fetch(:adjustment_cents).abs <= 1 }
      assert rows.all? { |row| row.fetch(:base_cents) * sign >= 0 }
    end
  end

  def test_recommended_grouped_snapshot_inverts_exactly_without_recalculation
    lines = [ grouped_line("a", article: "same", amount: 3, position: 1),
      grouped_line("b", article: "same", amount: 3, position: 2),
      grouped_line("c", article: "small", amount: 3, position: 3),
      grouped_line("d", article: "large", amount: 9, position: 4),
      grouped_line("e", article: "ht", amount: 100, position: 5, basis: "ht") ]
    snapshot = grouped_snapshot(lines)
    before = Marshal.load(Marshal.dump(snapshot))
    recalculations = []
    trace = TracePoint.new(:call) do |event|
      if %i[diagnose_grouped_snapshot diagnose_signed_allocation convert_amount group_diagnostic!].include?(event.method_id) &&
          event.path.end_with?("/synthetic_mixed_basis_calculator.rb")
        recalculations << event.method_id
      end
    end
    inverse = trace.enable { SyntheticMixedBasisCalculator.reverse_total_snapshot(snapshot: snapshot) }
    assert_empty recalculations
    assert_equal before, snapshot
    assert_equal snapshot, SyntheticMixedBasisCalculator.reverse_total_snapshot(snapshot: inverse)
    assert_equal [ -115, -23, -138 ], inverse.fetch(:totals).values_at(:base_cents, :tax_cents, :total_cents)
    assert_equal snapshot.fetch(:rounding_rule_version), inverse.fetch(:rounding_rule_version)
    original_rate = snapshot.fetch(:totals).fetch(:rates).first
    inverse_rate = inverse.fetch(:totals).fetch(:rates).first
    %i[exact_base_cents exact_tax_cents exact_ttc_cents initial_base_cents adjustment_cents
      base_cents tax_cents total_cents target_ttc_cents].each do |key|
      assert_equal(-original_rate.fetch(key), inverse_rate.fetch(key))
    end
    snapshot.fetch(:sources).first.fetch(:lines).zip(inverse.fetch(:sources).first.fetch(:lines)).each do |row, reversed|
      %i[amount_cents base_cents exact_base_cents rounding_residual_cents adjustment_cents total_cents].each do |key|
        assert_equal(-row.fetch(key), reversed.fetch(key))
      end
      assert_equal row.values_at(:id, :line_position, :rounding_rule_version),
        reversed.values_at(:id, :line_position, :rounding_rule_version)
      row.fetch(:members).zip(reversed.fetch(:members)).each do |member, inverse_member|
        %i[amount_cents unit_cents discount_unit_cents].each do |key|
          assert_equal(-member.fetch(key), inverse_member.fetch(key))
        end
        assert_equal member.values_at(:id, :line_position), inverse_member.values_at(:id, :line_position)
      end
    end
  end

  def test_grouped_accessory_fee_follows_the_single_qualified_rate
    lines = [ grouped_line("a", article: "product", amount: 10_000, position: 1, basis: "ht", rate: "5.5") ]
    fees = [ grouped_fee("shipping", amount: 1_200, basis: "ttc", position: 2, line_ids: [ "a" ]) ]
    before = Marshal.load(Marshal.dump([ lines, fees ]))
    snapshot = grouped_snapshot(lines, fees: fees, fee_allocation_rule: nil)
    allocation = snapshot.fetch(:sources).first.fetch(:fees).first.fetch(:allocations).first
    assert_equal [ BigDecimal("5.5"), 10_000, 1_200, 1_137 ],
      allocation.values_at(:tax_rate_percent, :weight_ht_cents, :amount_cents, :base_cents)
    assert_equal [ 11_137, 613, 11_750 ], snapshot.fetch(:totals).values_at(:base_cents, :tax_cents, :total_cents)
    assert_equal before, [ lines, fees ]
  end

  def test_grouped_multirate_ttc_fee_is_split_before_conversion_and_totals_reconcile
    lines = [ grouped_line("a", article: "one", amount: 10_000, position: 1, basis: "ht", rate: "5.5"),
      grouped_line("b", article: "two", amount: 5_000, position: 2, basis: "ht", rate: "20") ]
    fees = [ grouped_fee("shipping", amount: 1_200, basis: "ttc", position: 3, line_ids: %w[a b]) ]
    snapshot = grouped_snapshot(lines, fees: fees)
    fee = snapshot.fetch(:sources).first.fetch(:fees).first
    assert_equal [ [ 10_000, 800, 758 ], [ 5_000, 400, 333 ] ],
      fee.fetch(:allocations).map { |share| share.values_at(:weight_ht_cents, :amount_cents, :base_cents) }
    assert_equal 1_200, fee.fetch(:allocations).sum { |share| share.fetch(:amount_cents) }
    totals = snapshot.fetch(:totals)
    assert_equal [ 16_091, 1_659, 17_750 ], totals.values_at(:base_cents, :tax_cents, :total_cents)
    assert_equal totals.fetch(:total_cents), totals.fetch(:base_cents) + totals.fetch(:tax_cents)
    %i[base_cents tax_cents total_cents].each do |key|
      assert_equal totals.fetch(key), totals.fetch(:rates).sum { |rate| rate.fetch(key) }
    end
    entries = snapshot.fetch(:sources).first.fetch(:lines) + fee.fetch(:allocations)
    totals.fetch(:rates).each do |rate|
      assert_equal rate.fetch(:base_cents),
        entries.select { |entry| entry.fetch(:tax_rate_percent) == rate.fetch(:tax_rate_percent) }
          .sum { |entry| entry.fetch(:base_cents) }
    end
    assert_equal snapshot, grouped_snapshot(lines.reverse, fees: fees)
  end

  def test_grouped_fee_uses_only_its_explicit_principal_and_net_bases
    lines = [ grouped_line("a", article: "one", amount: 10_000, position: 1, basis: "ht", rate: "5.5"),
      grouped_line("b", article: "discount", amount: -5_000, position: 2, basis: "ht", rate: "5.5"),
      grouped_line("c", article: "two", amount: 5_000, position: 3, basis: "ht", rate: "20") ]
    fee = grouped_fee("shipping", amount: 1_200, basis: "ttc", position: 4, line_ids: %w[a b c])
    allocations = grouped_snapshot(lines, fees: [ fee ]).fetch(:sources).first.fetch(:fees).first.fetch(:allocations)
    assert_equal [ [ 5_000, 600 ], [ 5_000, 600 ] ],
      allocations.map { |share| share.values_at(:weight_ht_cents, :amount_cents) }

    limited = fee.merge(line_ids: %w[a b])
    allocations = grouped_snapshot(lines, fees: [ limited ]).fetch(:sources).first.fetch(:fees).first.fetch(:allocations)
    assert_equal [ [ BigDecimal("5.5"), 5_000, 1_200 ] ],
      allocations.map { |share| share.values_at(:tax_rate_percent, :weight_ht_cents, :amount_cents) }
  end

  def test_grouped_fee_scope_preserves_individual_principal_after_line_regrouping
    lines = [ grouped_line("a", article: "same", amount: 10_000, position: 1, basis: "ht", rate: "5.5"),
      grouped_line("b", article: "same", amount: 10_000, position: 2, basis: "ht", rate: "5.5"),
      grouped_line("c", article: "other", amount: 5_000, position: 3, basis: "ht", rate: "20") ]
    fee = grouped_fee("shipping", amount: 1_200, basis: "ttc", position: 4, line_ids: %w[a c])
    snapshot = grouped_snapshot(lines, fees: [ fee ])
    assert_equal 2, snapshot.fetch(:sources).first.fetch(:lines).size
    allocations = snapshot.fetch(:sources).first.fetch(:fees).first.fetch(:allocations)
    assert_equal [ [ 10_000, 800 ], [ 5_000, 400 ] ],
      allocations.map { |share| share.values_at(:weight_ht_cents, :amount_cents) }
  end

  def test_grouped_fee_weights_use_exact_discounted_ht_for_ttc_principal
    lines = [ grouped_line("a", article: "one", amount: 12_000, position: 1, rate: "5.5", unit: 13_000, discount: 1_000),
      grouped_line("b", article: "two", amount: 5_000, position: 2, basis: "ht", rate: "20") ]
    fee = grouped_fee("shipping", amount: 1_000, basis: "ttc", position: 3, line_ids: %w[a b])
    shares = grouped_snapshot(lines, fees: [ fee ]).fetch(:sources).first.fetch(:fees).first.fetch(:allocations)
    assert_equal [ [ Rational(2_400_000, 211), 695 ], [ Rational(5_000), 305 ] ],
      shares.map { |share| share.values_at(:weight_ht_cents, :amount_cents) }
    assert_equal 1_000, shares.sum { |share| share.fetch(:amount_cents) }
  end

  def test_grouped_fee_residuals_are_explicit_and_preserve_contract
    lines = [ grouped_line("a", article: "one", amount: 10_000, position: 1, basis: "ht", rate: "5.5"),
      grouped_line("b", article: "two", amount: 5_000, position: 2, basis: "ht", rate: "20") ]
    fee = grouped_fee("shipping", amount: 1_201, basis: "ttc", position: 3, line_ids: %w[a b])
    assert_invalid(:fee_allocation_rule_required) { grouped_snapshot(lines, fees: [ fee ], fee_allocation_rule: nil) }
    snapshot = grouped_snapshot(lines, fees: [ fee ])
    shares = snapshot.fetch(:sources).first.fetch(:fees).first.fetch(:allocations)
    assert_equal [ [ 801, 1 ], [ 400, 0 ] ], shares.map { |share| share.values_at(:amount_cents, :residual_cents) }
    assert_equal 1_201, shares.sum { |share| share.fetch(:amount_cents) }
    assert_equal 17_751, snapshot.fetch(:totals).fetch(:total_cents)

    tied = [ lines.first, grouped_line("b", article: "two", amount: 10_000, position: 2, basis: "ht", rate: "20") ]
    shares = grouped_snapshot(tied, fees: [ fee.merge(amount_cents: 1) ]).fetch(:sources).first.fetch(:fees).first.fetch(:allocations)
    assert_equal [ 1, 0 ], shares.map { |share| share.fetch(:amount_cents) }
  end

  def test_grouped_fee_base_adjustment_uses_recommended_rule_without_changing_ttc
    lines = [ grouped_line("a", article: "principal", amount: 100, position: 1, basis: "ht") ]
    fees = [ grouped_fee("fee1", amount: 3, basis: "ttc", position: 2, line_ids: [ "a" ]),
      grouped_fee("fee2", amount: 3, basis: "ttc", position: 3, line_ids: [ "a" ]) ]
    snapshot = grouped_snapshot(lines, fees: fees)
    shares = snapshot.fetch(:sources).first.fetch(:fees).map { |fee| fee.fetch(:allocations).first }
    assert_equal [ [ 3, 3, 0 ], [ 3, 2, -1 ] ],
      shares.map { |share| share.values_at(:amount_cents, :base_cents, :adjustment_cents) }
    assert_equal [ 105, 21, 126 ], snapshot.fetch(:totals).values_at(:base_cents, :tax_cents, :total_cents)
  end

  def test_grouped_ht_fee_and_explicit_zero_tax_qualification
    zero = grouped_line("a", article: "one", amount: 10_000, position: 1, basis: "ht", rate: "0")
      .merge(tax_treatment: "exempt", tax_legal_reference: "Synthetic exemption")
    lines = [ zero, grouped_line("b", article: "two", amount: 10_000, position: 2, basis: "ht", rate: "20") ]
    fee = grouped_fee("packing", amount: 1_200, basis: "ht", position: 3, line_ids: %w[a b])
    snapshot = grouped_snapshot(lines, fees: [ fee ])
    shares = snapshot.fetch(:sources).first.fetch(:fees).first.fetch(:allocations)
    assert_equal [ [ BigDecimal("0"), 600, 600 ], [ BigDecimal("20"), 600, 600 ] ],
      shares.map { |share| share.values_at(:tax_rate_percent, :amount_cents, :base_cents) }
    assert_equal [ "exempt", "Synthetic exemption" ], shares.first.values_at(:tax_treatment, :tax_legal_reference)
    assert_equal [ 21_200, 2_120, 23_320 ], snapshot.fetch(:totals).values_at(:base_cents, :tax_cents, :total_cents)
  end

  def test_grouped_fees_refuse_unqualified_kinds_sources_and_negative_bases
    line = grouped_line("a", article: "principal", amount: 100, position: 1, basis: "ht")
    fee = grouped_fee("shipping", amount: 3, basis: "ttc", position: 2, line_ids: [ "a" ])
    %w[independent_transport refundable_deposit].each do |kind|
      assert_invalid(:unsupported_fee) { grouped_snapshot([ line ], fees: [ fee.merge(kind: kind) ]) }
    end
    [ [], [ "missing" ], %w[a a] ].each do |ids|
      assert_invalid(:invalid_fee_scope) { grouped_snapshot([ line ], fees: [ fee.merge(line_ids: ids) ]) }
    end
    assert_invalid(:invalid_basis) { grouped_snapshot([ line ], fees: [ fee.merge(basis: nil) ]) }
    assert_invalid(:invalid_cents) { grouped_snapshot([ line ], fees: [ fee.merge(amount_cents: -3) ]) }
    assert_invalid(:duplicate_identifier) { grouped_snapshot([ line ], fees: [ fee.merge(id: "a") ]) }
    assert_invalid(:duplicate_order_index) { grouped_snapshot([ line ], fees: [ fee.merge(line_position: 1) ]) }
    assert_invalid(:invalid_fiscal_data) { grouped_snapshot([ line.merge(tax_rate_percent: nil) ], fees: [ fee ]) }
    negative = grouped_line("a", article: "principal", amount: -100, position: 1, basis: "ht")
    assert_invalid(:negative_allocation_base) { grouped_snapshot([ negative ], fees: [ fee ]) }
    zero = grouped_line("a", article: "principal", amount: 0, position: 1, basis: "ht", unit: 0)
    assert_invalid(:missing_allocation_base) { grouped_snapshot([ zero ], fees: [ fee ]) }
  end

  def test_grouped_snapshot_inverts_accessory_shares_without_recalculation
    lines = [ grouped_line("a", article: "one", amount: 10_000, position: 1, basis: "ht", rate: "5.5"),
      grouped_line("b", article: "two", amount: 5_000, position: 2, basis: "ht", rate: "20") ]
    fee = grouped_fee("shipping", amount: 1_201, basis: "ttc", position: 3, line_ids: %w[a b])
    snapshot = grouped_snapshot(lines, fees: [ fee ])
    before = Marshal.load(Marshal.dump(snapshot))
    recalculations = []
    trace = TracePoint.new(:call) do |event|
      if %i[diagnose_grouped_snapshot diagnose_signed_allocation convert_amount fee! group_diagnostic!].include?(event.method_id) &&
          event.path.end_with?("/synthetic_mixed_basis_calculator.rb")
        recalculations << event.method_id
      end
    end
    inverse = trace.enable { SyntheticMixedBasisCalculator.reverse_total_snapshot(snapshot: snapshot) }
    assert_empty recalculations
    assert_equal before, snapshot
    assert_equal snapshot, SyntheticMixedBasisCalculator.reverse_total_snapshot(snapshot: inverse)
    original_fee = snapshot.fetch(:sources).first.fetch(:fees).first
    reversed_fee = inverse.fetch(:sources).first.fetch(:fees).first
    assert_equal(-1_201, reversed_fee.fetch(:amount_cents))
    assert_equal original_fee.fetch(:line_ids), reversed_fee.fetch(:line_ids)
    original_fee.fetch(:allocations).zip(reversed_fee.fetch(:allocations)).each do |share, reversed|
      %i[amount_cents base_cents exact_base_cents residual_cents rounding_residual_cents adjustment_cents total_cents].each do |key|
        assert_equal(-share.fetch(key), reversed.fetch(key))
      end
      assert_equal share.fetch(:weight_ht_cents), reversed.fetch(:weight_ht_cents)
    end
  end

  def test_strict_ht_diagnostic_rounds_group_tax_not_the_ttc
    { half_away_from_zero: [ 1, 6 ], half_even: [ 0, 5 ] }.each do |mode, expected|
      [ 1, -1 ].each do |sign|
        result = SyntheticMixedBasisCalculator.diagnose_strict_ht(amounts_cents: [ 5 * sign ],
          tax_rate_percent: BigDecimal("10"), rounding_mode: mode)
        assert_equal [ 5 * sign, Rational(sign, 2), expected.first * sign, expected.last * sign ],
          result.values_at(:base_cents, :exact_tax_cents, :tax_cents, :total_cents)
      end
      result = SyntheticMixedBasisCalculator.diagnose_strict_ht(amounts_cents: [ 3, 3 ],
        tax_rate_percent: BigDecimal("20"), rounding_mode: mode)
      assert_equal [ 6, 1, 7 ], result.values_at(:base_cents, :tax_cents, :total_cents)
      full_rate = SyntheticMixedBasisCalculator.diagnose_strict_ht(amounts_cents: [ 1 ],
        tax_rate_percent: BigDecimal("100"), rounding_mode: mode)
      assert_equal [ 1, 1, 2 ], full_rate.values_at(:base_cents, :tax_cents, :total_cents)
    end
    assert_raises(ArgumentError) do
      SyntheticMixedBasisCalculator.diagnose_strict_ht(amounts_cents: [ 5 ], tax_rate_percent: BigDecimal("10"))
    end
    assert_invalid(:rounding_mode_required) do
      SyntheticMixedBasisCalculator.diagnose_strict_ht(amounts_cents: [ 5 ], tax_rate_percent: BigDecimal("10"),
        rounding_mode: :default)
    end
  end

  def test_arithmetic_refusals_return_exact_numeric_diagnostics
    %i[ttc_guaranteed_a ttc_guaranteed_b].each do |mode|
      [ 1, -1 ].each do |sign|
        entries = [ { amount_cents: sign, basis: "ht" }, { amount_cents: 3 * sign, basis: "ttc" } ]
        error = assert_raises(SyntheticMixedBasisCalculator::Invalid) do
          SyntheticMixedBasisCalculator.diagnose_rate_group(entries: entries,
            tax_rate_percent: BigDecimal("20"), rounding_mode: mode)
        end
        assert_equal :ambiguous_tax_rounding, error.code
        assert_equal [ Rational(20), mode ], error.details.values_at(:tax_rate_percent, :rounding_mode)
        assert_equal [ Rational(-7 * sign, 10), Rational(1, 2), Rational(-4 * sign, 5), Rational(3, 5), -sign, 1 ],
          error.details.values_at(:exact_difference_cents, :exact_limit_cents, :expected_difference_cents,
            :expected_limit_cents, :rounded_difference_cents, :rounded_limit_cents)
      end
    end
    corrupt = [ { tax_rate_percent: BigDecimal("20"), exact_base_cents: Rational(100),
      exact_tax_cents: Rational(20), exact_ttc_cents: Rational(120), initial_base_cents: 99, basis: "ht" } ]
    error = assert_raises(SyntheticMixedBasisCalculator::Invalid) do
      SyntheticMixedBasisCalculator.send(:group_diagnostic!, corrupt, rounding_mode: :ttc_guaranteed_a)
    end
    assert_equal :ambiguous_rounding, error.code
    assert_equal [ Rational(20), :ttc_guaranteed_a ], error.details.values_at(:tax_rate_percent, :rounding_mode)
    assert_equal [ 1, Rational(1, 2), 0 ],
      error.details.values_at(:adjustment_cents, :residual_bound_cents, :eligible_count)
  end

  def test_residual_bound_accounts_for_opposing_rounding_drifts
    entries = [ 4, 4, 4, 3 ].map { |amount| { amount_cents: amount, basis: "ttc" } }
    result = SyntheticMixedBasisCalculator.diagnose_rate_group(entries: entries,
      tax_rate_percent: BigDecimal("20"), rounding_mode: :ttc_guaranteed_a)
    assert_equal [ Rational(-1, 3), Rational(-1, 3), Rational(-1, 3), Rational(1, 2) ],
      result.fetch(:entries).map { |row| row.fetch(:rounding_residual_cents) }
    assert_equal [ 1, Rational(1), 13, 2, 15 ],
      result.fetch(:rate).values_at(:adjustment_cents, :residual_bound_cents, :base_cents, :tax_cents, :total_cents)
  end

  def test_total_credit_diagnostic_reverses_the_synthetic_snapshot_without_recalculation
    inputs = source("delivery", [ line("a", 100, "ht", "20"), line("b", 3, "ttc", "20"), line("c", 3, "ttc", "20") ])
    %i[ttc_guaranteed_a ttc_guaranteed_b].each do |mode|
      snapshot = calculate(inputs, rounding_mode: mode)
      before = Marshal.load(Marshal.dump(snapshot))
      recalculations = []
      trace = TracePoint.new(:call) do |event|
        if %i[call convert_amount group_diagnostic! rounding_half].include?(event.method_id) &&
            event.path.end_with?("/synthetic_mixed_basis_calculator.rb")
          recalculations << event.method_id
        end
      end
      inverse = trace.enable { SyntheticMixedBasisCalculator.reverse_total_snapshot(snapshot: snapshot) }
      assert_empty recalculations
      assert_equal before, snapshot
      assert_equal mode, inverse.fetch(:rounding_mode)
      assert_equal [ -105, -21, -126 ], inverse.fetch(:totals).values_at(:base_cents, :tax_cents, :total_cents)
      original_lines = snapshot.fetch(:sources).first.fetch(:lines)
      inverse_lines = inverse.fetch(:sources).first.fetch(:lines)
      original_lines.zip(inverse_lines).each do |original, reversed|
        %i[amount_cents base_cents exact_base_cents adjustment_cents total_cents].each do |key|
          assert_equal(-original.fetch(key), reversed.fetch(key))
        end
        assert_equal original.values_at(:id, :quantity, :basis), reversed.values_at(:id, :quantity, :basis)
        assert_nil reversed.fetch(:tax_cents)
      end
      rate = snapshot.fetch(:totals).fetch(:rates).first
      reversed_rate = inverse.fetch(:totals).fetch(:rates).first
      %i[base_cents tax_cents total_cents exact_base_cents adjustment_cents].each do |key|
        assert_equal(-rate.fetch(key), reversed_rate.fetch(key))
      end
      assert_equal rate.fetch(:residual_bound_cents), reversed_rate.fetch(:residual_bound_cents)
    end
    legacy = calculate(inputs, rounding_mode: :ttc_guaranteed_a)
    legacy[:rounding_mode] = :retired_rule
    legacy.fetch(:totals)[:rounding_mode] = :retired_rule
    legacy.fetch(:sources).each do |source|
      source.fetch(:totals)[:rounding_mode] = :retired_rule
      source.fetch(:lines).each { |line| line[:rounding_mode] = :retired_rule }
    end
    inverse = SyntheticMixedBasisCalculator.reverse_total_snapshot(snapshot: legacy)
    assert_equal :retired_rule, inverse.fetch(:rounding_mode)
    assert_equal [ -105, -21, -126 ], inverse.fetch(:totals).values_at(:base_cents, :tax_cents, :total_cents)
  end

  def test_total_credit_diagnostic_reverses_accessory_fee_shares_and_rejects_incomplete_snapshots
    inputs = source("delivery", [ line("a", 10_000, "ht", "5.5"), line("b", 5_000, "ht", "20") ],
      [ fee("delivery-fee", 1_200, "ttc") ])
    %i[ttc_guaranteed_a ttc_guaranteed_b].each do |mode|
      snapshot = calculate(inputs, rounding_mode: mode)
      inverse = SyntheticMixedBasisCalculator.reverse_total_snapshot(snapshot: snapshot)
      original_fee = snapshot.fetch(:sources).first.fetch(:fees).first
      inverse_fee = inverse.fetch(:sources).first.fetch(:fees).first
      assert_equal(-1_200, inverse_fee.fetch(:amount_cents))
      original_fee.fetch(:allocations).zip(inverse_fee.fetch(:allocations)).each do |original, reversed|
        %i[amount_cents base_cents exact_base_cents residual_cents].each do |key|
          assert_equal(-original.fetch(key), reversed.fetch(key))
        end
        assert_equal original.fetch(:weight_ht_cents), reversed.fetch(:weight_ht_cents)
      end
    end
    snapshot = calculate(inputs, rounding_mode: :ttc_guaranteed_a)
    incomplete = Marshal.load(Marshal.dump(snapshot))
    incomplete.fetch(:totals).delete(:base_cents)
    assert_invalid(:invalid_synthetic_snapshot) { SyntheticMixedBasisCalculator.reverse_total_snapshot(snapshot: incomplete) }
    inconsistent = Marshal.load(Marshal.dump(snapshot))
    inconsistent.fetch(:totals)[:tax_cents] += 1
    assert_invalid(:invalid_synthetic_snapshot) { SyntheticMixedBasisCalculator.reverse_total_snapshot(snapshot: inconsistent) }
    unsupported = snapshot.merge(version: "unknown")
    assert_invalid(:invalid_synthetic_snapshot) { SyntheticMixedBasisCalculator.reverse_total_snapshot(snapshot: unsupported) }
  end

  def test_requires_explicit_rules_for_residual_allocations
    lines = [ line("a", 100, "ht", "20"), line("b", 3, "ttc", "20"), line("c", 3, "ttc", "20") ]
    assert_invalid(:allocation_rule_required) do
      calculate(source("delivery", lines), rounding_mode: :ttc_guaranteed_a, allocation_rule: nil)
    end
    fee_lines = [ line("a", 10_000, "ht", "5.5"), line("b", 5_000, "ht", "20") ]
    assert_invalid(:fee_allocation_rule_required) do
      calculate(source("delivery", fee_lines, [ fee("fee", 1, "ht") ]),
        rounding_mode: :ttc_guaranteed_a, fee_allocation_rule: nil)
    end
    result = calculate(source("delivery", [ line("a", 100, "ht", "20") ]),
      rounding_mode: :ttc_guaranteed_a, allocation_rule: nil, fee_allocation_rule: nil)
    assert_equal [ 100, 20, 120 ], result.fetch(:totals).values_at(:base_cents, :tax_cents, :total_cents)
    assert_raises(ArgumentError) do
      SyntheticMixedBasisCalculator.call(sources: [ source("delivery", lines) ], rounding_mode: :ttc_guaranteed_a)
    end
    assert_invalid(:invalid_allocation_rule) do
      calculate(source("delivery", lines), rounding_mode: :ttc_guaranteed_a, allocation_rule: :unknown)
    end
    assert_invalid(:invalid_fee_allocation_rule) do
      calculate(source("delivery", fee_lines), rounding_mode: :ttc_guaranteed_a, fee_allocation_rule: :unknown)
    end
  end

  def test_vat_is_calculated_on_the_rate_group_not_summed_from_lines
    result = calculate(source("delivery", [ line("a", 3, "ht", "20"), line("b", 3, "ht", "20") ]),
      rounding_mode: :ttc_guaranteed_a)
    assert_equal [ 6, 1, 7 ], result.fetch(:totals).values_at(:base_cents, :tax_cents, :total_cents)
    assert_equal [ "rate_group_only", "rate_group_only" ],
      result.fetch(:sources).first.fetch(:lines).map { |row| row.fetch(:tax_status) }
  end

  def test_invoice_rate_rounding_is_distinct_from_per_delivery_diagnostic_rounding
    assert_invalid(:delivery_rounding_mismatch) do
      calculate(source("one", [ line("a", 3, "ht", "20") ]),
        source("two", [ line("b", 3, "ht", "20") ]), rounding_mode: :ttc_guaranteed_a)
    end
  end

  def test_refuses_unqualified_zero_rate_and_ambiguous_fee_qualifications
    assert_invalid(:invalid_fiscal_data) do
      calculate(source("delivery", [ line("a", 100, "ht", "0") ]), rounding_mode: :ttc_guaranteed_a)
    end
    zero = line("zero", 100, "ht", "0", treatment: "exempt", reference: "Synthetic exemption")
    result = calculate(source("delivery", [ zero ], [ fee("fee", 10, "ttc") ]), rounding_mode: :ttc_guaranteed_a)
    assert_equal [ 110, 0, 110 ], result.fetch(:totals).values_at(:base_cents, :tax_cents, :total_cents)

    different = line("different", 100, "ht", "0", treatment: "taxable", reference: "Synthetic zero rate")
    separate = calculate(source("delivery", [ zero, different ]), rounding_mode: :ttc_guaranteed_a)
    assert_equal [ [ "exempt", "Synthetic exemption", 100 ], [ "taxable", "Synthetic zero rate", 100 ] ],
      separate.fetch(:totals).fetch(:qualifications).map { |row| row.values_at(:tax_treatment, :tax_legal_reference, :base_cents) }
    assert_invalid(:ambiguous_fee_qualification) do
      calculate(source("delivery", [ zero, different ], [ fee("fee", 10, "ht") ]), rounding_mode: :ttc_guaranteed_a)
    end
  end

  def test_refuses_unknown_sources_bases_kinds_and_inexact_values
    assert_invalid(:invalid_sources) { calculate(rounding_mode: :ttc_guaranteed_a) }
    assert_invalid(:invalid_fiscal_data) do
      calculate(source("delivery", [ line("a", 100, "unknown", "20") ]), rounding_mode: :ttc_guaranteed_a)
    end
    assert_invalid(:unsupported_fee) do
      calculate(source("delivery", [ line("a", 100, "ht", "20") ], [ fee("fee", 10, "ht", kind: "deposit") ]),
        rounding_mode: :ttc_guaranteed_a)
    end
    assert_invalid(:missing_allocation_base) do
      calculate(source("delivery", [ line("a", 0, "ht", "20") ], [ fee("fee", 10, "ht") ]),
        rounding_mode: :ttc_guaranteed_a)
    end
    invalid_rate = line("a", 100, "ht", "20").merge(tax_rate_percent: 20.0)
    assert_invalid(:invalid_fiscal_data) { calculate(source("delivery", [ invalid_rate ]), rounding_mode: :ttc_guaranteed_a) }
    assert_invalid(:invalid_cents) do
      calculate(source("delivery", [ line("a", 100.0, "ht", "20", unit: 100) ]), rounding_mode: :ttc_guaranteed_a)
    end
    assert_invalid(:invalid_cents) do
      calculate(source("delivery", [ line("a", -100, "ht", "20") ]), rounding_mode: :ttc_guaranteed_a)
    end
    assert_invalid(:invalid_input) do
      calculate(source("delivery", [ line("a", 100, "ht", "20").merge(version: 2) ]),
        rounding_mode: :ttc_guaranteed_a)
    end
  end

  def test_rejects_duplicate_sources_and_lines
    one = source("delivery", [ line("a", 100, "ht", "20") ])
    assert_invalid(:duplicate_source) { calculate(one, one, rounding_mode: :ttc_guaranteed_a) }
    assert_invalid(:duplicate_line) do
      calculate(source("delivery", [ line("a", 100, "ht", "20"), line("a", 100, "ht", "20") ]),
        rounding_mode: :ttc_guaranteed_a)
    end
    assert_invalid(:duplicate_order_index) do
      calculate(source("delivery", [ line("a", 100, "ht", "20", index: 1), line("b", 100, "ht", "20", index: 1) ]),
        rounding_mode: :ttc_guaranteed_a)
    end
  end
end
