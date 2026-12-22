class BillingB2cPartialCreditWorkflow
  FORMAT = "b2c_test_partial_credit_v1"
  SNAPSHOT_KEYS = %w[actor_id declared_at format handover_trace_id not_valid reason request_key
    source_invoice_id source_invoice_number source_order_id test].freeze
  private_constant :FORMAT, :SNAPSHOT_KEYS

  def self.issue!(actor:, order_id:, invoice_id:, request_key:, handover_event_id:, lines:, fees: [])
    raise BillingB2cCreditWorkflow::Invalid.new(:partial_credit_disabled)
  end

  def self.verify!(credit:, invoice:, invoice_fiscal:, actor_id:, request_key:)
    snapshot = credit.snapshot
    unless snapshot.is_a?(Hash) && snapshot.keys.sort == SNAPSHOT_KEYS.sort &&
        snapshot["format"] == FORMAT && snapshot["test"] == true && snapshot["not_valid"] == true &&
        snapshot["actor_id"].is_a?(Integer) && snapshot["actor_id"].positive? &&
        (actor_id.nil? || snapshot["actor_id"] == actor_id) &&
        snapshot["request_key"] == request_key && credit.request_key == request_key &&
        snapshot["source_order_id"] == invoice.b2c_order_id && snapshot["source_invoice_id"] == invoice.id &&
        snapshot["source_invoice_number"] == invoice.number && credit.shop_id == invoice.shop_id &&
        credit.kind == "credit" && credit.original_invoice_id == invoice.id && credit.original_kind == "invoice" &&
        credit.billing_issuer_id == invoice.billing_issuer_id && credit.issuer_snapshot == invoice.issuer_snapshot &&
        credit.legal_snapshot == { "version" => 1, "test" => true, "not_valid" => true,
          "customer_quality" => "consumer", "sale_country" => "FR" } &&
        credit.billing_credit_lines.none? && credit.billing_credit_fees.none?
      raise BillingB2cCreditWorkflow::Invalid.new(:request_key_conflict)
    end
    declared_at = Time.iso8601(snapshot.fetch("declared_at"))
    unless declared_at.iso8601(6) == snapshot["declared_at"]
      raise BillingB2cCreditWorkflow::Invalid.new(:request_key_conflict)
    end
    trace = trace!(invoice:, trace_id: snapshot["handover_trace_id"])
    unless trace.reason == snapshot["reason"] && trace.occurred_at <= declared_at
      raise BillingB2cCreditWorkflow::Invalid.new(:handover_uncertain)
    end
    fiscal = credit.fiscal_snapshot
    lines = fiscal.fetch("lines").map do |line|
      { order_item_id: line.fetch("source_item_id"), quantity: line.fetch("quantity") }
    end
    fees = fiscal.fetch("fees").map do |fee|
      { allocation_key: fee.fetch("allocation_key"), commercial_cents: fee.fetch("commercial_cents") }
    end
    expected = calculate!(invoice_fiscal:, lines: BillingB2cHandover.normalize_items!(lines),
      fees: normalize_fees!(fees))
    unless expected == fiscal && credit.amount_cents == fiscal.dig("totals", "total_cents")
      raise BillingB2cCreditWorkflow::Invalid.new(:request_key_conflict)
    end
    verify_event_quantities!(trace:, lines: fiscal.fetch("lines"), credits: [])
    files = BillingDocumentFile.where(shop_id: credit.shop_id, billing_document_id: credit.id).to_a
    raise BillingDocumentFileArchive::InvalidFile unless files.one?
    BillingB2cCreditWorkflow.send(:verify_file!, document: credit, file: files.sole)
  rescue BillingB2cHandover::Invalid, BillingFiscalCalculation::Invalid, FiscalTtcConversion::Unreconstructible,
      KeyError, TypeError, ArgumentError => error
    raise BillingB2cCreditWorkflow::Invalid.new(:request_key_conflict), cause: error
  end

  def self.normalize_fees!(fees)
    unless fees.is_a?(Array) && fees.all? { |fee| fee.is_a?(Hash) &&
        fee.keys.sort == %i[allocation_key commercial_cents] &&
        fee[:allocation_key].is_a?(String) && fee[:commercial_cents].is_a?(Integer) &&
        fee[:commercial_cents].positive? } &&
        fees.map { |fee| fee[:allocation_key] }.uniq.size == fees.size
      raise BillingB2cCreditWorkflow::Invalid.new(:invalid_partial_credit)
    end
    fees.sort_by { |fee| fee.fetch(:allocation_key) }
  end
  private_class_method :normalize_fees!

  def self.calculate!(invoice_fiscal:, lines:, fees:)
    originals = invoice_fiscal.fetch("lines").map do |line|
      line.merge("original_line_id" => line.fetch("source_item_id"))
    end
    fee_sources = invoice_fiscal.fetch("fees").each_with_index.map do |fee, index|
      fee.merge("original_fee_id" => index + 1)
    end
    requested = lines.map do |line|
      { original_line_id: line.fetch("order_item_id"), quantity: line.fetch("quantity") }
    end
    requested_fees = fees.map do |fee|
      matches = fee_sources.select { |source| source.fetch("allocation_key") == fee.fetch(:allocation_key) }
      raise BillingB2cCreditWorkflow::Invalid.new(:invalid_partial_credit) unless matches.one?
      { original_fee_id: matches.sole.fetch("original_fee_id"), commercial_cents: fee.fetch(:commercial_cents) }
    end
    indexed = originals.index_by { |line| line.fetch("original_line_id") }
    preview_lines = requested.map do |line|
      source = indexed[line.fetch(:original_line_id)] ||
        raise(BillingB2cCreditWorkflow::Invalid.new(:invalid_partial_credit))
      item = source.fetch("item").deep_dup
      quantity = BigDecimal(line.fetch(:quantity))
      item["quantity"] = quantity.to_s("F")
      item["line_total_cents"] = ProductPricing.line_total_cents(price_cents: item.fetch("unit_price_cents"), quantity:)
      BillingFiscalCalculation.send(:fiscal_line!, item)
    end
    preview_fees = requested_fees.map do |fee|
      source = fee_sources.fetch(fee.fetch(:original_fee_id) - 1)
      base = BillingFiscalCalculation.send(:fee_base!, fee.fetch(:commercial_cents),
        source.dig("item", "price_basis"), [ BigDecimal(source.fetch("tax_rate_percent")) ])
      source.merge("base_cents" => base, "commercial_cents" => fee.fetch(:commercial_cents))
    end
    totals = BillingFiscalCalculation.send(:totals!, preview_lines + preview_fees)
    expected = totals.slice("base_cents", "tax_cents", "total_cents").transform_keys(&:to_sym)
    result = BillingFiscalCalculation.credit!(originals:, lines: requested, expected:,
      original_fees: fee_sources, fees: requested_fees)
    result["lines"].each { |line| line["source_item_id"] = line.fetch("original_line_id") }
    result
  rescue KeyError, TypeError, ArgumentError => error
    raise BillingB2cCreditWorkflow::Invalid.new(:invalid_partial_credit), cause: error
  end
  private_class_method :calculate!

  def self.trace!(invoice:, trace_id:)
    events = BillingB2cHandoverEvent.where(shop_id: invoice.shop_id, order_id: invoice.b2c_order_id).lock.to_a
    index = events.index_by(&:id)
    trace = index[trace_id]
    unless trace && trace.action == "amend" && BillingB2cCreditWorkflow::REASONS.include?(trace.reason)
      raise BillingB2cCreditWorkflow::Invalid.new(:handover_uncertain)
    end
    current = trace
    visited = {}
    while current && current.id != invoice.b2c_handover_event_id
      raise BillingB2cCreditWorkflow::Invalid.new(:handover_uncertain) if visited[current.id]
      visited[current.id] = true
      current = index[current.original_event_id]
    end
    raise BillingB2cCreditWorkflow::Invalid.new(:handover_uncertain) unless current
    trace
  end
  private_class_method :trace!

  def self.verify_event_quantities!(trace:, lines:, credits:)
    declared = trace.items.to_h { |item| [ item.fetch("order_item_id"), BigDecimal(item.fetch("quantity")) ] }
    previous = credits.select { |credit| credit.snapshot["handover_trace_id"] == trace.id }
      .flat_map { |credit| credit.fiscal_snapshot.fetch("lines") }
    lines.each do |line|
      id = line.fetch("source_item_id")
      used = previous.select { |prior| prior.fetch("source_item_id") == id }
        .sum { |prior| BigDecimal(prior.fetch("quantity")) }
      unless declared.key?(id) && used + BigDecimal(line.fetch("quantity")) <= declared.fetch(id)
        raise BillingB2cCreditWorkflow::Invalid.new(:handover_quantity_exceeded)
      end
    end
  end
  private_class_method :verify_event_quantities!

  def self.check_budgets!(invoice_fiscal:, trace:, calculated:, credits:)
    verify_event_quantities!(trace:, lines: calculated.fetch("lines"), credits:)
    all = credits.map(&:fiscal_snapshot) + [ calculated ]
    invoice_fiscal.fetch("lines").each do |source|
      entries = all.flat_map { |fiscal| fiscal.fetch("lines") }
        .select { |line| line.fetch("source_item_id") == source.fetch("source_item_id") }
      quantity = entries.sum { |line| BigDecimal(line.fetch("quantity")) }
      base = entries.sum { |line| line.fetch("base_cents") }
      commercial = entries.sum { |line| line.fetch("commercial_cents") }
      if quantity > BigDecimal(source.fetch("quantity")) || base > source.fetch("base_cents") ||
          commercial > source.fetch("commercial_cents")
        raise BillingB2cCreditWorkflow::Invalid.new(:line_budget_exceeded)
      end
      if quantity == BigDecimal(source.fetch("quantity")) &&
          (base != source.fetch("base_cents") || commercial != source.fetch("commercial_cents"))
        raise BillingB2cCreditWorkflow::Invalid.new(:final_line_rounding_mismatch)
      end
    end
    invoice_fiscal.fetch("fees").each do |source|
      entries = all.flat_map { |fiscal| fiscal.fetch("fees") }
        .select { |fee| fee.fetch("allocation_key") == source.fetch("allocation_key") }
      base = entries.sum { |fee| fee.fetch("base_cents") }
      commercial = entries.sum { |fee| fee.fetch("commercial_cents") }
      if base > source.fetch("base_cents") || commercial > source.fetch("commercial_cents")
        raise BillingB2cCreditWorkflow::Invalid.new(:fee_budget_exceeded)
      end
      if commercial == source.fetch("commercial_cents") && base != source.fetch("base_cents")
        raise BillingB2cCreditWorkflow::Invalid.new(:final_fee_rounding_mismatch)
      end
    end
    invoice_fiscal.fetch("totals").fetch("rates").each do |source|
      rate = BigDecimal(source.fetch("tax_rate_percent"))
      entries = all.flat_map { |fiscal| fiscal.fetch("totals").fetch("rates") }
        .select { |entry| BigDecimal(entry.fetch("tax_rate_percent")) == rate }
      fields = %w[base_cents tax_cents total_cents]
      if fields.any? { |field| entries.sum { |entry| entry.fetch(field) } > source.fetch(field) }
        raise BillingB2cCreditWorkflow::Invalid.new(:rate_budget_exceeded)
      end
      source_lines = invoice_fiscal.fetch("lines").select { |line| BigDecimal(line.fetch("tax_rate_percent")) == rate }
      source_fees = invoice_fiscal.fetch("fees").select { |fee| BigDecimal(fee.fetch("tax_rate_percent")) == rate }
      exhausted_lines = source_lines.all? do |line|
        all.flat_map { |f| f.fetch("lines") }.select { |row| row.fetch("source_item_id") == line.fetch("source_item_id") }
          .sum { |row| BigDecimal(row.fetch("quantity")) } == BigDecimal(line.fetch("quantity"))
      end
      exhausted_fees = source_fees.all? do |fee|
        all.flat_map { |f| f.fetch("fees") }.select { |row| row.fetch("allocation_key") == fee.fetch("allocation_key") }
          .sum { |row| row.fetch("commercial_cents") } == fee.fetch("commercial_cents")
      end
      if exhausted_lines && exhausted_fees &&
          fields.any? { |field| entries.sum { |entry| entry.fetch(field) } != source.fetch(field) }
        raise BillingB2cCreditWorkflow::Invalid.new(:final_rate_rounding_mismatch)
      end
    end
  rescue KeyError, TypeError, ArgumentError => error
    raise BillingB2cCreditWorkflow::Invalid.new(:invalid_partial_credit), cause: error
  end
  private_class_method :check_budgets!
end
