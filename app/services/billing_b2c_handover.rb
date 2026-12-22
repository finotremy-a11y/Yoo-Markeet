# Isolated synthetic laboratory only; not a sales transition or proof of consumer status.
# items: [{ order_item_id: Integer, quantity: String | Integer | BigDecimal }, ...]
# A nonempty subset of locked OrderItems, with declared quantities no greater than
# the ordered quantities. Floats, extra keys and duplicates are rejected. Decimal
# formatting and item order are normalized for replay; actor, order, action and
# predecessor must match.
# correct! and invalidate! reference the immediate current tip, not always the root.
# Corrections replace only the current declaration and never rewrite history.
# invalidate! appends an empty snapshot. amend! declares a correction or a
# successive post-invoice return/non-delivery event without changing documents.
# Requires RAILS_ENV=test, BILLING_ISOLATED_TEST=1, BILLING_B2C_HANDOVER_TEST=1
# and the database/server identity verified by BillingIsolatedSchemaGuard.
# Returns a persisted, readonly BillingB2cHandoverEvent; active_for! returns that
# order's active attestation or nil after the same transactional authorization checks.
# request_key is a lowercase UUID scoped to the shop. Replaying a superseded
# event returns that same inactive event, not the current active attestation.
class BillingB2cHandover
  class Invalid < StandardError; end
  class Conflict < Invalid; end

  UUID = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/
  QUANTITY = /\A[0-9]{1,9}(?:\.[0-9]{1,3})?\z/
  MAX_ID = 9_223_372_036_854_775_807
  AMEND_REASONS = %w[attestation_error goods_returned goods_not_delivered].freeze

  def self.record!(actor:, order_id:, request_key:, items:)
    append!(actor:, order_id:, request_key:, items:, action: "record", original_event_id: nil)
  end

  def self.correct!(actor:, order_id:, request_key:, original_event_id:, items:)
    append!(actor:, order_id:, request_key:, items:, action: "correct", original_event_id:)
  end

  def self.invalidate!(actor:, order_id:, request_key:, original_event_id:)
    append!(actor:, order_id:, request_key:, original_event_id:, items: [], action: "invalidate")
  end

  def self.amend!(actor:, order_id:, request_key:, original_event_id:, reason:, items:)
    BillingB2cHandoverAccess.verify!
    raise Invalid, "Invalid correction reason" unless AMEND_REASONS.include?(reason)

    append!(actor:, order_id:, request_key:, original_event_id:, items:, action: "amend", reason:)
  end

  def self.active_for!(actor:, order_id:)
    BillingB2cHandoverAccess.verify!
    unless actor.is_a?(User) && valid_id?(actor.id) && valid_id?(order_id)
      raise Invalid, "Malformed handover identity"
    end
    BillingB2cHandoverAccess.with_order!(actor_id: actor.id, order_id:) do |_user, order, _items|
      BillingB2cHandoverEvent.active.find_by(shop_id: order.shop_id, order_id: order.id)
    end
  end

  def self.normalize_items!(items)
    raise Invalid, "A nonempty item subset is required" unless items.is_a?(Array) && items.any?

    result = items.map do |item|
      unless item.is_a?(Hash) && item.keys.sort_by(&:to_s) == %i[order_item_id quantity] &&
          valid_id?(item[:order_item_id])
        raise Invalid, "Malformed item"
      end
      quantity = item[:quantity]
      text = case quantity
      when String then quantity
      when Integer then quantity.to_s
      when BigDecimal then quantity.to_s("F")
      else raise Invalid, "Quantity must be an exact decimal, never a float"
      end
      unless QUANTITY.match?(text) && BigDecimal(text).positive?
        raise Invalid, "Quantity must be positive with at most three decimal places"
      end
      { "order_item_id" => item.fetch(:order_item_id), "quantity" => BigDecimal(text).to_s("F") }
    end.sort_by { |item| item.fetch("order_item_id") }
    unless result.map { |item| item.fetch("order_item_id") }.uniq.size == result.size
      raise Invalid, "Duplicate OrderItem"
    end
    result
  end

  def self.validate_event!(event, order, source_items)
    unless event.shop_id == order.shop_id && event.order_id == order.id &&
        event.request_key.is_a?(String) && UUID.match?(event.request_key) &&
        %w[record correct invalidate amend].include?(event.action)
      raise Invalid, "Invalid handover identity"
    end
    events = BillingB2cHandoverEvent.where(shop_id: order.shop_id, order_id: order.id)
    return validate_amend!(event, order, source_items, events) if event.action == "amend"

    raise Invalid, "Unexpected correction reason" if event.reason.present?
    if event.action == "invalidate"
      raise Invalid, "Withdrawal cannot declare handed-over items" unless event.items == []
    else
      validate_subset!(event.items, source_items)
    end
    if event.action == "record"
      raise Conflict, "Withdrawal is terminal until an explicit correction" if events.where(action: "invalidate").exists?
      unless event.original_event_id.nil? && %w[ready in_delivery].include?(order.status) && !events.exists?
        raise Conflict, "A fresh handover requires a ready order without a previous trace"
      end
    else
      predecessor = events.find_by(id: event.original_event_id)
      unless valid_id?(event.original_event_id) &&
          (event.action == "invalidate" || %w[ready in_delivery delivered].include?(order.status)) &&
          predecessor && (%w[record correct].include?(predecessor.action) ||
            (predecessor.action == "amend" && predecessor.reason == "attestation_error")) &&
          !events.where(original_event_id: event.original_event_id).exists?
        raise Conflict, "Operation must reference the active attestation of this order"
      end
      if event.action == "correct" &&
          BillingDocument.where(shop_id: order.shop_id, b2c_order_id: order.id, kind: "invoice").exists?
        raise Conflict, "A billed handover requires a credit"
      end
    end
  end

  def self.validate_amend!(event, order, source_items, events)
    raise Invalid, "Invalid correction reason" unless AMEND_REASONS.include?(event.reason)
    predecessor = events.lock.find_by(id: event.original_event_id)
    unless predecessor && !events.where(original_event_id: predecessor.id).exists?
      raise Conflict, "Correction must extend the current chain tip"
    end

    validate_subset!(event.items, source_items)
    invoices = BillingDocument.where(shop_id: order.shop_id, b2c_order_id: order.id, kind: "invoice")
      .lock.limit(2).to_a
    if event.reason == "attestation_error"
      unless predecessor.action == "invalidate" && invoices.empty? &&
          %w[ready in_delivery delivered].include?(order.status)
        raise Conflict, "Correction requires an unbilled withdrawal"
      end
      return
    end

    valid_predecessor = predecessor.action == "invalidate" ||
      (predecessor.action == "amend" && %w[goods_returned goods_not_delivered].include?(predecessor.reason))
    unless valid_predecessor && invoices.one? && BillingB2cInvoiceWorkflow.available?
      raise Conflict, "Invoice link or correction predecessor is ambiguous"
    end
    invoice = invoices.sole
    BillingB2cInvoiceWorkflow.send(:verify_archived_document!, document: invoice)
    raise Conflict, "Invoice does not match the handover chain" unless
      chain_contains_event?(predecessor, invoice.b2c_handover_event_id, events)
    validate_invoice_quantities!(event.items, invoice.fiscal_snapshot)
  rescue BillingDocumentFileArchive::InvalidFile, BillingDocumentFileArchive::IntegrityError,
      BillingDocumentFileArchive::MissingFile, BillingB2cInvoiceWorkflow::Invalid,
      BillingB2cInvoiceWorkflow::Unavailable, ArgumentError, TypeError => error
    raise Conflict, "Invoice or correction evidence is unavailable", cause: error
  end
  private_class_method :validate_amend!

  def self.validate_subset!(items, source_items)
    expected = source_items.index_by(&:id)
    normalized = items.map do |item|
      raise Invalid, "Malformed item" unless item.is_a?(Hash) &&
        item.keys.sort == %w[order_item_id quantity]
      { order_item_id: item["order_item_id"], quantity: item["quantity"] }
    end
    canonical = normalize_items!(normalized)
    unless canonical == items && canonical.all? do |item|
        source = expected[item.fetch("order_item_id")]
        source && BigDecimal(item.fetch("quantity")) <= source.quantity
      end
      raise Invalid, "Declared quantities do not match the order"
    end
  end
  private_class_method :validate_subset!

  def self.validate_invoice_quantities!(items, fiscal_snapshot)
    lines = fiscal_snapshot.is_a?(Hash) && fiscal_snapshot["lines"]
    raise Conflict, "Invoice quantities are unavailable" unless lines.is_a?(Array) && lines.any?

    frozen_quantities = {}
    lines.each do |line|
      unless line.is_a?(Hash) && valid_id?(line["source_item_id"]) &&
          line["quantity"].is_a?(String) && QUANTITY.match?(line["quantity"]) &&
          BigDecimal(line["quantity"]).positive? && !frozen_quantities.key?(line["source_item_id"])
        raise Conflict, "Invoice quantities are malformed"
      end
      frozen_quantities[line["source_item_id"]] = BigDecimal(line["quantity"])
    end
    unless items.all? do |item|
        frozen = frozen_quantities[item.fetch("order_item_id")]
        frozen && BigDecimal(item.fetch("quantity")) <= frozen
      end
      raise Invalid, "Declared quantities exceed the invoiced lines"
    end
  end
  private_class_method :validate_invoice_quantities!

  def self.chain_contains_event?(tip, event_id, events)
    seen = []
    current = tip
    while current
      raise Conflict, "Handover chain is ambiguous" if seen.include?(current.id)
      seen << current.id
      return true if current.id == event_id
      current = current.original_event_id && events.find_by(id: current.original_event_id)
    end
    false
  end
  private_class_method :chain_contains_event?

  def self.valid_id?(value)
    value.is_a?(Integer) && value.between?(1, MAX_ID)
  end

  def self.append!(actor:, order_id:, request_key:, items:, action:, original_event_id:, reason: nil)
    BillingB2cHandoverAccess.verify!
    unless valid_id?(order_id) && actor.is_a?(User) && valid_id?(actor.id) &&
        request_key.is_a?(String) && UUID.match?(request_key) &&
        (action == "record" ? original_event_id.nil? : valid_id?(original_event_id))
      raise Invalid, "Malformed handover request"
    end
    snapshot = action == "invalidate" ? [] : normalize_items!(items)
    BillingB2cHandoverAccess.with_order!(actor_id: actor.id, order_id:) do |user, order, source_items|
      # The shop lock serializes even reuse of one key for two different orders.
      existing = BillingB2cHandoverEvent.find_by(shop_id: order.shop_id, request_key:)
      attributes = { shop_id: order.shop_id, order_id: order.id, actor_id: user.id,
        request_key:, action:, original_event_id:, items: snapshot }
      attributes[:reason] = reason if action == "amend"
      if existing
        unless attributes.all? { |key, value| existing.public_send(key) == value }
          raise Conflict, "Request key reused with different data"
        end
        next existing
      end
      # Reject foreign predecessors under the existing locks before tenant association validation.
      validate_event!(BillingB2cHandoverEvent.new(attributes), order, source_items)
      event = BillingB2cHandoverEvent.create!(attributes).reload
      if ENV[BillingB2cFollowupGuard::FLAG] == "1" &&
          (action == "record" || action == "correct" || (action == "amend" && reason == "attestation_error"))
        BillingB2cFollowupWorkflow.record_handover!(order:, event:, items: source_items)
      end
      event
    end
  end
  private_class_method :append!
end
