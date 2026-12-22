require "bigdecimal"
require "date"
require_relative "../../app/services/fiscal_rate"
require_relative "../../app/services/fiscal_tax_totals"

class SyntheticMixedBasisCalculator
  class Invalid < StandardError
    attr_reader :code, :details

    def initialize(code, details: nil)
      @code = code
      @details = details
      super(code.to_s)
    end
  end

  LINE_KEYS = %i[id order_index quantity unit_cents discount_unit_cents amount_cents basis tax_rate_percent tax_treatment tax_legal_reference].freeze
  FEE_KEYS = %i[id order_index kind amount_cents basis].freeze
  SOURCE_KEYS = %i[id lines fees].freeze
  GROUPED_LINE_KEYS = %i[id article_id line_position quantity unit_cents discount_unit_cents amount_cents
    basis tax_rate_percent tax_treatment tax_legal_reference delivery_date].freeze
  GROUPED_FEE_KEYS = %i[id line_position kind amount_cents basis line_ids].freeze
  ROUNDING_MODES = %i[ttc_guaranteed_a ttc_guaranteed_b].freeze
  ALLOCATION_RULE = :largest_remainder_last_converted_v1
  RECOMMENDED_ROUNDING_RULE = :half_away_from_zero_v1
  RECOMMENDED_ALLOCATION_RULE = :largest_remainder_absolute_base_position_v2
  FEE_ALLOCATION_RULE = :weight_desc_rate_asc_v1
  SIGNED_SNAPSHOT_AMOUNTS = %i[unit_cents discount_unit_cents amount_cents exact_base_cents exact_tax_cents
    exact_ttc_cents initial_base_cents adjustment_cents base_cents tax_cents total_cents target_ttc_cents
    final_difference_cents floor_cents residual_cents rounding_residual_cents].freeze
  SNAPSHOT_DIAGNOSTIC_AMOUNTS = %i[weight_ht_cents residual_bound_cents].freeze
  private_constant :LINE_KEYS, :FEE_KEYS, :SOURCE_KEYS, :GROUPED_LINE_KEYS, :GROUPED_FEE_KEYS,
    :SIGNED_SNAPSHOT_AMOUNTS, :SNAPSHOT_DIAGNOSTIC_AMOUNTS

  def self.call(sources:, rounding_mode:, allocation_rule:, fee_allocation_rule:)
    raise Invalid.new(:rounding_mode_required) unless ROUNDING_MODES.include?(rounding_mode)
    raise Invalid.new(:invalid_allocation_rule) unless allocation_rule.nil? || allocation_rule == ALLOCATION_RULE
    raise Invalid.new(:invalid_fee_allocation_rule) unless fee_allocation_rule.nil? || fee_allocation_rule == FEE_ALLOCATION_RULE
    raise Invalid.new(:invalid_sources) unless sources.is_a?(Array) && sources.any?

    seen_sources = []
    all_entries = []
    result_sources = sources.map do |source|
      validate_keys!(source, SOURCE_KEYS)
      id = identifier!(source.fetch(:id))
      raise Invalid.new(:duplicate_source) if seen_sources.include?(id)

      seen_sources << id
      lines = source.fetch(:lines)
      fees = source.fetch(:fees)
      raise Invalid.new(:invalid_source) unless lines.is_a?(Array) && lines.any? && fees.is_a?(Array)

      calculated_lines = lines.map { |line| line!(line, rounding_mode:) }
      raise Invalid.new(:duplicate_line) unless calculated_lines.map { |line| line.fetch(:id) }.uniq.size == lines.size

      calculated_fees = fees.map { |fee| fee!(fee, calculated_lines, rounding_mode:, fee_allocation_rule:) }
      raise Invalid.new(:duplicate_fee) unless calculated_fees.map { |fee| fee.fetch(:id) }.uniq.size == fees.size

      indexes = (calculated_lines + calculated_fees).map { |item| item.fetch(:order_index) }
      raise Invalid.new(:duplicate_order_index) unless indexes.uniq.size == indexes.size

      entries = calculated_lines + calculated_fees.flat_map { |fee| fee.fetch(:allocations) }
      allocate_converted_bases!(entries, rounding_mode:, allocation_rule:)
      totals = totals!(entries, rounding_mode:, allocation_rule:)
      all_entries.concat(entries)
      { id: id, lines: calculated_lines, fees: calculated_fees, totals: totals }
    end
    totals = totals!(all_entries, rounding_mode:, allocation_rule:)
    totals.fetch(:rates).each do |rate|
      source_rates = result_sources.flat_map { |source| source.fetch(:totals).fetch(:rates) }
        .select { |row| row.fetch(:tax_rate_percent) == rate.fetch(:tax_rate_percent) }
      %i[base_cents tax_cents total_cents].each do |key|
        raise Invalid.new(:delivery_rounding_mismatch) unless source_rates.sum { |row| row.fetch(key) } == rate.fetch(key)
      end
    end
    { version: "synthetic_mixed_study_v3", currency: "EUR", rounding_mode: rounding_mode,
      allocation_rule: allocation_rule, fee_allocation_rule: fee_allocation_rule,
      sources: result_sources, totals: totals }
  end

  def self.convert_amount(amount_cents:, basis:, tax_rate_percent:, rounding_mode:, tax_treatment: "taxable",
      tax_legal_reference: nil)
    raise Invalid.new(:rounding_mode_required) unless ROUNDING_MODES.include?(rounding_mode)
    validate_fiscal_data!(amount_cents:, basis:, tax_rate_percent:, tax_treatment:, tax_legal_reference:)

    rate = tax_rate_percent.to_r
    exact_base = basis == "ht" ? Rational(amount_cents) : Rational(amount_cents * 100) / (100 + rate)
    exact_tax = exact_base * rate / 100
    contract_ttc = basis == "ht" ? exact_base + exact_tax : Rational(amount_cents)
    target_ttc = contract_ttc.round(half: rounding_half(rounding_mode))
    if basis == "ht"
      base = amount_cents
    else
      base = exact_base.round(half: rounding_half(rounding_mode))
    end
    tax = target_ttc - base
    initial_base = exact_base.round(half: rounding_half(rounding_mode))
    { amount_cents: amount_cents, basis: basis, exact_base_cents: exact_base, exact_tax_cents: exact_tax,
      exact_ttc_cents: contract_ttc, initial_base_cents: initial_base, adjustment_cents: base - initial_base,
      base_cents: base, tax_cents: tax,
      total_cents: base + tax, target_ttc_cents: target_ttc, rounding_mode: rounding_mode }
  end

  def self.diagnose_rate_group(entries:, tax_rate_percent:, rounding_mode:, tax_treatment: "taxable",
      tax_legal_reference: nil)
    raise Invalid.new(:invalid_sources) unless entries.is_a?(Array) && entries.any?

    converted = entries.map do |entry|
      validate_keys!(entry, %i[amount_cents basis])
      fiscal = convert_amount(amount_cents: entry.fetch(:amount_cents), basis: entry.fetch(:basis),
        tax_rate_percent:, rounding_mode:, tax_treatment:, tax_legal_reference:)
      fiscal.merge(tax_rate_percent: tax_rate_percent,
        rounding_residual_cents: fiscal.fetch(:initial_base_cents) - fiscal.fetch(:exact_base_cents))
    end
    { entries: converted, rate: group_diagnostic!(converted, rounding_mode:) }
  end

  def self.diagnose_signed_allocation(entries:, tax_rate_percent:, rounding_mode:, allocation_rule:,
      tax_treatment: "taxable", tax_legal_reference: nil)
    unless [ nil, ALLOCATION_RULE, RECOMMENDED_ALLOCATION_RULE ].include?(allocation_rule)
      raise Invalid.new(:invalid_allocation_rule)
    end
    if allocation_rule == RECOMMENDED_ALLOCATION_RULE && rounding_mode != :ttc_guaranteed_a
      raise Invalid.new(:rounding_mode_required)
    end
    raise Invalid.new(:invalid_sources) unless entries.is_a?(Array) && entries.any?

    entries.each do |entry|
      validate_keys!(entry, %i[amount_cents basis order_index])
      order_index!(entry.fetch(:order_index))
    end
    raise Invalid.new(:duplicate_order_index) unless entries.map { |entry| entry.fetch(:order_index) }.uniq.size == entries.size

    result = diagnose_rate_group(entries: entries.map { |entry| entry.slice(:amount_cents, :basis) },
      tax_rate_percent:, rounding_mode:, tax_treatment:, tax_legal_reference:)
    rows = result.fetch(:entries).zip(entries).map do |row, input|
      row.merge(order_index: input.fetch(:order_index), tax_cents: nil, tax_status: "rate_group_only")
    end
    delta = result.fetch(:rate).fetch(:adjustment_cents)
    if !delta.zero? && allocation_rule.nil?
      raise Invalid.new(:allocation_rule_required, details: { adjustment_cents: delta })
    end

    candidates = rows.select do |row|
      drift = row.fetch(:rounding_residual_cents)
      row.fetch(:basis) == "ttc" && (delta.positive? ? drift.negative? : drift.positive?)
    end.sort_by do |row|
      key = [ -row.fetch(:rounding_residual_cents).abs ]
      key << -row.fetch(:exact_base_cents).abs if allocation_rule == RECOMMENDED_ALLOCATION_RULE
      key << -row.fetch(:order_index)
    end
    if candidates.size < delta.abs
      raise Invalid.new(:ambiguous_rounding, details: { adjustment_cents: delta, eligible_count: candidates.size })
    end

    candidates.first(delta.abs).each do |row|
      adjustment = delta <=> 0
      base = row.fetch(:initial_base_cents) + adjustment
      validate_adjusted_sign!(amount: row.fetch(:amount_cents), base:, adjustment:)
      row[:base_cents] = base
      row[:adjustment_cents] = adjustment
    end
    unless rows.sum { |row| row.fetch(:base_cents) } == result.fetch(:rate).fetch(:base_cents)
      raise Invalid.new(:ambiguous_rounding, details: { adjustment_cents: delta })
    end
    { entries: rows, rate: result.fetch(:rate), allocation_rule: allocation_rule }
  end

  def self.diagnose_grouped_snapshot(lines:, rounding_rule:, allocation_rule:, fees: [], fee_allocation_rule: nil)
    raise Invalid.new(:rounding_mode_required) unless rounding_rule == RECOMMENDED_ROUNDING_RULE
    raise Invalid.new(:invalid_allocation_rule) unless allocation_rule == RECOMMENDED_ALLOCATION_RULE
    raise Invalid.new(:invalid_fee_allocation_rule) unless fee_allocation_rule.nil? || fee_allocation_rule == FEE_ALLOCATION_RULE
    raise Invalid.new(:invalid_sources) unless lines.is_a?(Array) && lines.any?
    raise Invalid.new(:invalid_sources) unless fees.is_a?(Array)

    normalized = lines.map { |line| grouped_line!(line) }
    raise Invalid.new(:duplicate_line) unless normalized.map { |line| line.fetch(:id) }.uniq.size == normalized.size
    normalized_fees = fees.map { |fee| grouped_fee!(fee, normalized) }
    ids = normalized.map { |line| line.fetch(:id) } + normalized_fees.map { |fee| fee.fetch(:id) }
    raise Invalid.new(:duplicate_identifier) unless ids.uniq.size == ids.size

    positions = (normalized + normalized_fees).map { |entry| entry.fetch(:line_position) }
    if positions.any?(&:nil?)
      raise Invalid.new(:invalid_order_index) unless positions.all?(&:nil?)
    elsif positions.uniq.size != positions.size
      raise Invalid.new(:duplicate_order_index)
    end

    normalized.group_by { |line| line.fetch(:tax_rate_percent) }.each_value do |rows|
      qualifications = rows.map { |row| row.values_at(:tax_treatment, :tax_legal_reference) }.uniq
      raise Invalid.new(:ambiguous_tax_qualification) unless qualifications.one?
    end
    groups = normalized.group_by do |line|
      line.values_at(:article_id, :unit_cents, :discount_unit_cents, :basis, :tax_rate_percent,
        :tax_treatment, :tax_legal_reference, :delivery_date) + [ line.fetch(:quantity) <=> 0 ]
    end.map { |_, members| grouped_entry!(members) }
    ordered = if positions.all?(&:nil?)
      (groups + normalized_fees).sort_by { |entry| entry.fetch(:id) }.reverse
    else
      (groups + normalized_fees).sort_by { |entry| entry.fetch(:line_position) }
    end
    ordered.each_with_index { |entry, index| entry[:order_index] = index }
    groups.sort_by! { |group| group.fetch(:order_index) }
    normalized_fees.sort_by! { |fee| fee.fetch(:order_index) }
    fiscal_lines = normalized.map do |line|
      line.merge(convert_amount(amount_cents: line.fetch(:amount_cents), basis: line.fetch(:basis),
        tax_rate_percent: line.fetch(:tax_rate_percent), rounding_mode: :ttc_guaranteed_a,
        tax_treatment: line.fetch(:tax_treatment), tax_legal_reference: line.fetch(:tax_legal_reference)))
    end
    calculated_fees = normalized_fees.map do |fee|
      associated_lines = fiscal_lines.select { |line| fee.fetch(:line_ids).include?(line.fetch(:id)) }
      fee!(fee.slice(*FEE_KEYS), associated_lines, rounding_mode: :ttc_guaranteed_a, fee_allocation_rule:)
        .merge(line_position: fee.fetch(:line_position), line_ids: fee.fetch(:line_ids).sort)
    end
    entries = groups + calculated_fees.flat_map { |fee| fee.fetch(:allocations) }

    rates = entries.group_by { |entry| entry.fetch(:tax_rate_percent) }.sort.map do |rate, rows|
      representative = rows.first
      result = diagnose_signed_allocation(entries: rows.map { |row| row.slice(:amount_cents, :basis, :order_index) },
        tax_rate_percent: rate, rounding_mode: :ttc_guaranteed_a, allocation_rule: allocation_rule,
        tax_treatment: representative.fetch(:tax_treatment),
        tax_legal_reference: representative.fetch(:tax_legal_reference))
      rows.zip(result.fetch(:entries)).each do |row, calculated|
        row.merge!(calculated, rounding_rule_version: rounding_rule)
      end
      { tax_rate_percent: rate }.merge(result.fetch(:rate), allocation_rule: allocation_rule)
    end
    totals = { rates: rates, base_cents: rates.sum { |rate| rate.fetch(:base_cents) },
      tax_cents: rates.sum { |rate| rate.fetch(:tax_cents) },
      total_cents: rates.sum { |rate| rate.fetch(:total_cents) } }
    { version: "synthetic_grouped_study_v2", currency: "EUR", rounding_mode: :ttc_guaranteed_a,
      rounding_rule_version: rounding_rule, allocation_rule: allocation_rule, fee_allocation_rule: fee_allocation_rule,
      sources: [ { id: "synthetic-grouped-source", lines: groups, fees: calculated_fees, totals: totals } ], totals: totals }
  end

  def self.grouped_fee!(fee, lines)
    validate_keys!(fee, GROUPED_FEE_KEYS)
    identifier!(fee.fetch(:id))
    position = fee.fetch(:line_position)
    order_index!(position) unless position.nil?
    raise Invalid.new(:unsupported_fee) unless fee.fetch(:kind) == "accessory"
    cents!(fee.fetch(:amount_cents))
    raise Invalid.new(:invalid_basis) unless %w[ht ttc].include?(fee.fetch(:basis))

    ids = fee.fetch(:line_ids)
    unless ids.is_a?(Array) && ids.any? && ids.uniq.size == ids.size &&
        ids.all? { |id| lines.any? { |line| line.fetch(:id) == id } }
      raise Invalid.new(:invalid_fee_scope)
    end
    fee.dup
  end
  private_class_method :grouped_fee!

  def self.grouped_line!(line)
    validate_keys!(line, GROUPED_LINE_KEYS)
    identifier!(line.fetch(:id))
    identifier!(line.fetch(:article_id))
    position = line.fetch(:line_position)
    order_index!(position) unless position.nil?
    quantity = line.fetch(:quantity)
    unless quantity.is_a?(String) && quantity.match?(/\A-?(?:0|[1-9]\d*)(?:\.\d{1,3})?\z/)
      raise Invalid.new(:invalid_quantity)
    end
    quantity = BigDecimal(quantity)
    raise Invalid.new(:invalid_quantity) if quantity.zero? || quantity.abs > 1_000_000_000

    unit = cents!(line.fetch(:unit_cents))
    discount = cents!(line.fetch(:discount_unit_cents))
    raise Invalid.new(:invalid_discount) if discount > unit
    validate_fiscal_data!(amount_cents: line.fetch(:amount_cents), basis: line.fetch(:basis),
      tax_rate_percent: line.fetch(:tax_rate_percent), tax_treatment: line.fetch(:tax_treatment),
      tax_legal_reference: line.fetch(:tax_legal_reference))
    unless ((unit - discount) * quantity.to_r).round(half: :up) == line.fetch(:amount_cents)
      raise Invalid.new(:commercial_mismatch)
    end
    date = line.fetch(:delivery_date)
    begin
      raise Invalid.new(:invalid_delivery_date) unless date.is_a?(String) &&
        date.match?(/\A\d{4}-\d{2}-\d{2}\z/) && Date.iso8601(date).iso8601 == date
    rescue Date::Error
      raise Invalid.new(:invalid_delivery_date)
    end
    line.merge(quantity: quantity)
  end
  private_class_method :grouped_line!

  def self.grouped_entry!(members)
    representative = members.first
    quantity = members.sum { |member| member.fetch(:quantity) }
    amount = members.sum { |member| member.fetch(:amount_cents) }
    contract = ((representative.fetch(:unit_cents) - representative.fetch(:discount_unit_cents)) *
      quantity.to_r).round(half: :up)
    raise Invalid.new(:grouped_contract_mismatch, details: { amount_cents: amount, grouped_amount_cents: contract }) unless amount == contract

    representative.merge(id: members.map { |member| member.fetch(:id) }.min,
      line_position: members.map { |member| member.fetch(:line_position) }.compact.max,
      quantity: quantity, amount_cents: amount, members: members.sort_by { |member| member.fetch(:id) })
  end
  private_class_method :grouped_entry!

  def self.diagnose_strict_ht(amounts_cents:, tax_rate_percent:, rounding_mode:, tax_treatment: "taxable",
      tax_legal_reference: nil)
    raise Invalid.new(:invalid_sources) unless amounts_cents.is_a?(Array) && amounts_cents.any?
    half = { half_away_from_zero: :up, half_even: :even }[rounding_mode]
    raise Invalid.new(:rounding_mode_required) unless half

    amounts_cents.each do |amount|
      validate_fiscal_data!(amount_cents: amount, basis: "ht", tax_rate_percent:,
        tax_treatment:, tax_legal_reference:)
    end
    base = amounts_cents.sum
    exact_tax = base * tax_rate_percent.to_r / 100
    tax = exact_tax.round(half: half)
    { base_cents: base, exact_tax_cents: exact_tax, tax_cents: tax, total_cents: base + tax,
      rounding_mode: rounding_mode }
  end

  def self.validate_adjusted_sign!(amount:, base:, adjustment:)
    return unless (amount.positive? && base.negative?) || (amount.negative? && base.positive?) ||
      (amount.zero? && !base.zero?)

    raise Invalid.new(:rounding_sign_inversion,
      details: { amount_cents: amount, adjusted_base_cents: base, adjustment_cents: adjustment })
  end
  private_class_method :validate_adjusted_sign!

  def self.validate_fiscal_data!(amount_cents:, basis:, tax_rate_percent:, tax_treatment:, tax_legal_reference:)
    raise Invalid.new(:invalid_cents) unless amount_cents.is_a?(Integer)
    unless %w[ht ttc].include?(basis) && FiscalRate.valid?(tax_rate_percent) &&
        FiscalRate.valid_treatment?(tax_rate_percent, tax_treatment) &&
        (tax_legal_reference.nil? || tax_legal_reference.is_a?(String)) &&
        FiscalRate.valid_reference?(tax_rate_percent, tax_legal_reference)
      raise Invalid.new(:invalid_fiscal_data)
    end
  end
  private_class_method :validate_fiscal_data!

  def self.reverse_total_snapshot(snapshot:)
    unless snapshot.is_a?(Hash) &&
        %w[synthetic_mixed_study_v3 synthetic_grouped_study_v1 synthetic_grouped_study_v2].include?(snapshot[:version]) &&
        snapshot[:rounding_mode].is_a?(Symbol) &&
        snapshot[:sources].is_a?(Array) && snapshot[:sources].any? &&
        snapshot[:totals].is_a?(Hash) && snapshot[:totals][:rates].is_a?(Array) && snapshot[:totals][:rates].any?
      raise Invalid.new(:invalid_synthetic_snapshot)
    end
    snapshot.fetch(:sources).each do |source|
      unless source.is_a?(Hash) && source[:lines].is_a?(Array) && source[:lines].any? &&
          source[:fees].is_a?(Array) && source[:totals].is_a?(Hash)
        raise Invalid.new(:invalid_synthetic_snapshot)
      end
      source.fetch(:lines).each do |line|
        validate_snapshot_amounts!(line, %i[amount_cents base_cents initial_base_cents adjustment_cents total_cents])
      end
      source.fetch(:fees).each do |fee|
        validate_snapshot_amounts!(fee, %i[amount_cents])
        raise Invalid.new(:invalid_synthetic_snapshot) unless fee[:allocations].is_a?(Array)

        fee.fetch(:allocations).each do |allocation|
          validate_snapshot_amounts!(allocation, %i[amount_cents base_cents initial_base_cents adjustment_cents total_cents])
        end
      end
      validate_snapshot_totals!(source.fetch(:totals))
    end
    validate_snapshot_totals!(snapshot.fetch(:totals))
    reverse_snapshot_value!(snapshot)
  end

  def self.validate_snapshot_totals!(totals)
    validate_snapshot_amounts!(totals, %i[base_cents tax_cents total_cents])
    rates = totals[:rates]
    raise Invalid.new(:invalid_synthetic_snapshot) unless rates.is_a?(Array) && rates.any?

    rates.each { |rate| validate_snapshot_amounts!(rate, %i[base_cents tax_cents total_cents adjustment_cents]) }
    %i[base_cents tax_cents total_cents].each do |key|
      raise Invalid.new(:invalid_synthetic_snapshot) unless rates.sum { |rate| rate.fetch(key) } == totals.fetch(key)
    end
    raise Invalid.new(:invalid_synthetic_snapshot) unless totals.fetch(:base_cents) + totals.fetch(:tax_cents) == totals.fetch(:total_cents) &&
      rates.all? { |rate| rate.fetch(:base_cents) + rate.fetch(:tax_cents) == rate.fetch(:total_cents) }
  end
  private_class_method :validate_snapshot_totals!

  def self.validate_snapshot_amounts!(value, keys)
    unless value.is_a?(Hash) && keys.all? { |key| value[key].is_a?(Integer) }
      raise Invalid.new(:invalid_synthetic_snapshot)
    end
  end
  private_class_method :validate_snapshot_amounts!

  def self.reverse_snapshot_value!(value)
    case value
    when Hash
      value.to_h do |key, item|
        if key.to_s.end_with?("_cents")
          unless (SIGNED_SNAPSHOT_AMOUNTS + SNAPSHOT_DIAGNOSTIC_AMOUNTS).include?(key) &&
              (item.nil? || item.is_a?(Integer) || item.is_a?(Rational))
            raise Invalid.new(:invalid_synthetic_snapshot)
          end
          [ key, item && SIGNED_SNAPSHOT_AMOUNTS.include?(key) ? -item : item ]
        else
          [ key, reverse_snapshot_value!(item) ]
        end
      end
    when Array
      value.map { |item| reverse_snapshot_value!(item) }
    when String
      value.dup
    when NilClass, Symbol, Integer, Rational, BigDecimal, TrueClass, FalseClass
      value
    else
      raise Invalid.new(:invalid_synthetic_snapshot)
    end
  end
  private_class_method :reverse_snapshot_value!

  def self.line!(line, rounding_mode:)
    validate_keys!(line, LINE_KEYS)
    id = identifier!(line.fetch(:id))
    order_index!(line.fetch(:order_index))
    quantity = line.fetch(:quantity)
    unless quantity.is_a?(String) && quantity.match?(/\A(?:0|[1-9]\d*)(?:\.\d{1,3})?\z/)
      raise Invalid.new(:invalid_quantity)
    end
    quantity = BigDecimal(quantity)
    raise Invalid.new(:invalid_quantity) unless quantity.positive? && quantity <= 1_000_000_000

    unit = cents!(line.fetch(:unit_cents))
    discount = cents!(line.fetch(:discount_unit_cents))
    amount = cents!(line.fetch(:amount_cents))
    raise Invalid.new(:invalid_discount) if discount > unit
    raise Invalid.new(:commercial_mismatch) unless ((unit - discount) * quantity.to_r).round(half: :up) == amount

    fiscal = convert_amount(amount_cents: amount, basis: line.fetch(:basis), tax_rate_percent: line.fetch(:tax_rate_percent),
      rounding_mode:, tax_treatment: line.fetch(:tax_treatment), tax_legal_reference: line.fetch(:tax_legal_reference))
    line.merge(id: id).merge(fiscal)
  end
  private_class_method :line!

  def self.fee!(fee, lines, rounding_mode:, fee_allocation_rule:)
    validate_keys!(fee, FEE_KEYS)
    id = identifier!(fee.fetch(:id))
    index = order_index!(fee.fetch(:order_index))
    raise Invalid.new(:unsupported_fee) unless fee.fetch(:kind) == "accessory"

    amount = cents!(fee.fetch(:amount_cents))
    basis = fee.fetch(:basis)
    raise Invalid.new(:invalid_basis) unless %w[ht ttc].include?(basis) || (amount.zero? && basis.nil?)
    return fee.merge(id: id, allocations: []) if amount.zero?

    groups = lines.group_by { |line| line.fetch(:tax_rate_percent) }
    weights = groups.to_h { |rate, rows| [ rate, rows.sum { |row| row.fetch(:exact_base_cents) } ] }
    raise Invalid.new(:negative_allocation_base) if weights.values.any?(&:negative?)

    weights.reject! { |_, weight| weight.zero? }
    raise Invalid.new(:missing_allocation_base) if weights.empty?

    qualifications = groups.transform_values do |rows|
      values = rows.map { |row| row.values_at(:tax_treatment, :tax_legal_reference) }.uniq
      raise Invalid.new(:ambiguous_fee_qualification) unless values.one?

      values.first
    end
    denominator = weights.values.sum
    shares = weights.transform_values { |weight| (amount * weight / denominator).floor }
    remaining = amount - shares.values.sum
    raise Invalid.new(:fee_allocation_rule_required) if remaining.positive? && fee_allocation_rule.nil?

    selected = weights.keys.sort_by { |rate| [ -weights.fetch(rate), rate ] }.first(remaining)
    allocations = weights.keys.sort.map do |rate|
      floor = shares.fetch(rate)
      residual = selected.include?(rate) ? 1 : 0
      commercial = floor + residual
      treatment, reference = qualifications.fetch(rate)
      fiscal = convert_amount(amount_cents: commercial, basis: basis, tax_rate_percent: rate, rounding_mode:,
        tax_treatment: treatment, tax_legal_reference: reference)
      { order_index: index, tax_rate_percent: rate, tax_treatment: treatment, tax_legal_reference: reference,
        weight_ht_cents: weights.fetch(rate), floor_cents: floor, residual_cents: residual,
        amount_cents: commercial, basis: basis }.merge(fiscal)
    end
    fee.merge(id: id, allocations: allocations)
  end
  private_class_method :fee!

  def self.allocate_converted_bases!(entries, rounding_mode:, allocation_rule:)
    entries.group_by { |entry| entry.fetch(:tax_rate_percent) }.each_value do |group|
      diagnostic = group_diagnostic!(group, rounding_mode:)
      target = diagnostic.fetch(:base_cents)
      target_ttc = diagnostic.fetch(:target_ttc_cents)
      delta = diagnostic.fetch(:adjustment_cents)
      converted = group.select { |entry| entry.fetch(:basis) == "ttc" }
      converted.each do |entry|
        entry[:base_cents] = entry.fetch(:initial_base_cents)
        entry[:adjustment_cents] = 0
      end
      raise Invalid.new(:allocation_rule_required) if !delta.zero? && allocation_rule.nil?

      candidates = converted.select do |entry|
        drift = entry.fetch(:initial_base_cents) - entry.fetch(:exact_base_cents)
        delta.positive? ? drift.negative? : drift.positive?
      end.sort_by do |entry|
        drift = entry.fetch(:initial_base_cents) - entry.fetch(:exact_base_cents)
        [ -drift.abs, -entry.fetch(:order_index) ]
      end
      raise Invalid.new(:ambiguous_rounding) if candidates.size < delta.abs

      candidates.first(delta.abs).each do |entry|
        adjustment = delta <=> 0
        base = entry.fetch(:initial_base_cents) + adjustment
        raise Invalid.new(:ambiguous_rounding) unless base.between?(0, entry.fetch(:amount_cents))

        entry[:adjustment_cents] = adjustment
        entry[:base_cents] = base
        entry[:total_cents] = entry.fetch(:target_ttc_cents)
      end
      group.each do |entry|
        entry[:tax_cents] = nil
        entry[:tax_status] = "rate_group_only"
      end
      raise Invalid.new(:ambiguous_rounding) unless group.sum { |entry| entry.fetch(:base_cents) } == target &&
        target.between?(0, target_ttc)
    end
  end
  private_class_method :allocate_converted_bases!

  def self.totals!(entries, rounding_mode:, allocation_rule:)
    rates = entries.group_by { |entry| entry.fetch(:tax_rate_percent) }.sort.map do |rate, group|
      diagnostic = group_diagnostic!(group, rounding_mode:)
      base = diagnostic.fetch(:base_cents)
      raise Invalid.new(:ambiguous_rounding) unless group.sum { |entry| entry.fetch(:base_cents) } == base

      { tax_rate_percent: rate }.merge(diagnostic, allocation_rule: allocation_rule)
    end
    totals = { rates: rates, base_cents: rates.sum { |row| row.fetch(:base_cents) },
      tax_cents: rates.sum { |row| row.fetch(:tax_cents) }, total_cents: rates.sum { |row| row.fetch(:total_cents) } }
    qualifications = entries.group_by do |entry|
      entry.values_at(:tax_rate_percent, :tax_treatment, :tax_legal_reference)
    end.map do |(rate, treatment, reference), group|
      { tax_rate_percent: rate, tax_treatment: treatment, tax_legal_reference: reference }
        .merge(base_cents: group.sum { |entry| entry.fetch(:base_cents) },
          exact_base_cents: group.sum { |entry| entry.fetch(:exact_base_cents) },
          exact_tax_cents: group.sum { |entry| entry.fetch(:exact_tax_cents) })
    end.sort_by { |row| [ row.fetch(:tax_rate_percent), row.fetch(:tax_treatment), row[:tax_legal_reference].to_s ] }
    totals.merge(qualifications: qualifications, rounding_mode: rounding_mode,
      target_ttc_cents: totals.fetch(:total_cents), final_difference_cents: 0)
  end
  private_class_method :totals!

  def self.rounding_half(rounding_mode)
    rounding_mode == :ttc_guaranteed_a ? :up : :even
  end
  private_class_method :rounding_half

  def self.group_diagnostic!(group, rounding_mode:)
    rate = group.first.fetch(:tax_rate_percent).to_r / 100
    raise Invalid.new(:unsupported_tax_tolerance, details: { tax_rate_percent: rate * 100 }) if rate >= 1

    exact_base = group.sum { |entry| entry.fetch(:exact_base_cents) }
    exact_tax = group.sum { |entry| entry.fetch(:exact_tax_cents) }
    exact_ttc = group.sum { |entry| entry.fetch(:exact_ttc_cents) }
    initial_base = group.sum { |entry| entry.fetch(:initial_base_cents) }
    base = exact_base.round(half: rounding_half(rounding_mode))
    target_ttc = exact_ttc.round(half: rounding_half(rounding_mode))
    tax = target_ttc - base
    delta = base - initial_base
    drifts = group.select { |entry| entry.fetch(:basis) == "ttc" }
      .map { |entry| entry.fetch(:initial_base_cents) - entry.fetch(:exact_base_cents) }
    excess = drifts.select(&:positive?).sum
    deficit = -drifts.select(&:negative?).sum
    bound = if delta.positive?
      deficit - excess + Rational(1, 2)
    elsif delta.negative?
      excess - deficit + Rational(1, 2)
    end
    eligible = delta.positive? ? drifts.count(&:negative?) : drifts.count(&:positive?)
    if bound && (delta.abs > bound || delta.abs > eligible)
      raise Invalid.new(:ambiguous_rounding, details: {
        tax_rate_percent: rate * 100, rounding_mode: rounding_mode,
        exact_base_cents: exact_base, initial_base_cents: initial_base, adjustment_cents: delta,
        positive_residual_cents: excess, negative_residual_cents: deficit,
        residual_bound_cents: bound, eligible_count: eligible
      })
    end

    expected_tax = base * rate
    exact_difference = tax - exact_tax
    expected_difference = tax - expected_tax
    rounded_difference = tax - expected_tax.round(half: rounding_half(rounding_mode))
    expected_limit = Rational(1, 2) * (1 + rate)
    if exact_difference.abs > Rational(1, 2) || expected_difference.abs > expected_limit || rounded_difference.abs > 1
      raise Invalid.new(:ambiguous_tax_rounding, details: {
        tax_rate_percent: rate * 100, rounding_mode: rounding_mode,
        base_cents: base, target_ttc_cents: target_ttc, tax_cents: tax, exact_tax_cents: exact_tax,
        exact_difference_cents: exact_difference, exact_limit_cents: Rational(1, 2),
        expected_difference_cents: expected_difference, expected_limit_cents: expected_limit,
        rounded_difference_cents: rounded_difference, rounded_limit_cents: 1
      })
    end
    { base_cents: base, tax_cents: tax, total_cents: target_ttc,
      exact_base_cents: exact_base, exact_tax_cents: exact_tax, exact_ttc_cents: exact_ttc,
      initial_base_cents: initial_base, adjustment_cents: delta, residual_bound_cents: bound,
      adjustment_within_residual_bound: true, target_ttc_cents: target_ttc, final_difference_cents: 0 }
  end
  private_class_method :group_diagnostic!

  def self.validate_keys!(value, keys)
    raise Invalid.new(:invalid_input) unless value.is_a?(Hash) && value.keys.size == keys.size && keys.all? { |key| value.key?(key) }
  end
  private_class_method :validate_keys!

  def self.identifier!(id)
    raise Invalid.new(:invalid_identifier) unless id.is_a?(String) && id.match?(/\A[a-zA-Z0-9._-]{1,128}\z/)

    id
  end
  private_class_method :identifier!

  def self.cents!(value)
    raise Invalid.new(:invalid_cents) unless value.is_a?(Integer) && value >= 0

    value
  end
  private_class_method :cents!

  def self.order_index!(value)
    raise Invalid.new(:invalid_order_index) unless value.is_a?(Integer) && value >= 0

    value
  end
  private_class_method :order_index!
end
