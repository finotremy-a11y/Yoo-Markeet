require "time"

class InvoiceDraftSourceCheck
  def self.note_reasons(note)
    order = note.order
    items = order.order_items.map(&:attributes)
    result = reasons(snapshot: note.snapshot, customer_id: note.professional_customer_id,
      order_customer_id: order.professional_customer_id, source_item_ids: items.map { |item| item.fetch("id") },
      order_fulfillment: order.confirmed_fulfillment, order_fulfillment_at: order.confirmed_fulfillment_at)
    result.concat(source_consistency_reasons(snapshot: note.snapshot, order: order.attributes, items:)).uniq
  end

  def self.reasons(snapshot:, customer_id:, order_customer_id:, source_item_ids:, order_fulfillment:, order_fulfillment_at:)
    return [ :incomplete_source ] unless snapshot.is_a?(Hash)

    reasons = []
    professional = snapshot["professional"]
    reasons << :customer_mismatch unless customer_id.is_a?(Integer) && customer_id.positive? &&
      order_customer_id == customer_id && professional.is_a?(Hash) && professional["customer_id"] == customer_id

    if !valid_fulfillment?(snapshot["fulfillment"], snapshot["fulfillment_at"]) ||
        !order_fulfillment.is_a?(Hash) || !order_fulfillment_at.respond_to?(:to_time)
      reasons << :missing_confirmation
    elsif snapshot["fulfillment"] != order_fulfillment ||
        Time.iso8601(snapshot.fetch("fulfillment_at")) != order_fulfillment_at.to_time
      reasons << :confirmation_mismatch
    end

    items = snapshot["items"]
    if !items.is_a?(Array) || items.empty? || !items.all? { |item| displayable_item?(item) }
      reasons << :incomplete_lines
    else
      ids = items.map { |item| item.fetch("id") }
      reasons << :duplicate_lines unless ids.uniq.size == ids.size
      reasons << :source_items_mismatch unless source_item_ids.is_a?(Array) && ids.sort == source_item_ids.sort
      bases = items.map { |item| item["price_basis"] }
      if !bases.all? { |basis| %w[ht ttc].include?(basis) }
        reasons << :unknown_price_basis
      elsif !bases.uniq.one?
        reasons << :mixed_price_bases
      end
      reasons << :inconsistent_line_amount if items.any? do |item|
        ProductPricing.line_total_cents(price_cents: item.fetch("unit_price_cents"),
          quantity: item.fetch("quantity")) != item.fetch("line_total_cents")
      end
    end

    amounts = snapshot.values_at("subtotal_cents", "fee_cents", "total_cents")
    if !amounts.all? { |amount| cents?(amount) }
      reasons << :incomplete_totals
    else
      subtotal, fee, total = amounts
      reasons << :inconsistent_totals unless subtotal + fee == total &&
        items.is_a?(Array) && items.all? { |item| item.is_a?(Hash) && cents?(item["line_total_cents"]) } &&
        items.sum { |item| item.fetch("line_total_cents") } == subtotal
      reasons << :fee_attachment_unverified if fee.positive?
    end
    reasons
  end

  def self.compatible_price_bases?(snapshots)
    snapshots.flat_map { |snapshot| snapshot.fetch("items").map { |item| item.fetch("price_basis") } }.uniq.one?
  end

  def self.source_consistency_reasons(snapshot:, order:, items:)
    return [ :incomplete_source ] unless snapshot.is_a?(Hash) && order.is_a?(Hash) &&
      items.is_a?(Array) && items.all? { |item| item.is_a?(Hash) }

    reasons = []
    amounts = %w[subtotal_cents fee_cents total_cents]
    if amounts.all? { |key| cents?(snapshot[key]) } && amounts.any? { |key| snapshot[key] != order[key] }
      reasons << :source_totals_mismatch
    end
    lines = snapshot["items"]
    if lines.is_a?(Array) && lines.all? { |item| displayable_item?(item) }
      indexed = items.to_h { |item| [ item["id"], item ] }
      if lines.any? { |line| indexed.key?(line["id"]) && !same_line?(line, indexed.fetch(line["id"])) }
        reasons << :source_lines_mismatch
      end
    end
    reasons
  end

  def self.displayable_item?(item)
    return false unless item.is_a?(Hash) && item["id"].is_a?(Integer) && item["id"].positive? &&
      %w[product_name unit_code].all? { |key| item[key].is_a?(String) && !item[key].strip.empty? } &&
      cents?(item["unit_price_cents"]) && item["unit_price_cents"] <= ProductPricing::MAX_PRICE_CENTS &&
      cents?(item["line_total_cents"])

    ExactQuantity.parse(item["quantity"]).positive?
  rescue ExactQuantity::Invalid
    false
  end

  def self.cents?(amount)
    amount.is_a?(Integer) && amount >= 0
  end

  def self.timestamp?(value)
    return false unless value.is_a?(String)

    Time.iso8601(value)
    true
  rescue ArgumentError
    false
  end
  private_class_method :timestamp?

  def self.valid_fulfillment?(fulfillment, confirmation)
    return false unless fulfillment.is_a?(Hash) && timestamp?(confirmation)

    point = fulfillment["point"]
    slot = fulfillment["slot"]
    return false unless point.is_a?(Hash) && point["id"].is_a?(Integer) && point["id"].positive? &&
      %w[pickup delivery].include?(point["mode"]) &&
      %w[name location].all? { |key| point[key].is_a?(String) && !point[key].strip.empty? } &&
      fulfillment["slot_id"].is_a?(Integer) && fulfillment["slot_id"].positive? &&
      slot.is_a?(Hash) && %w[starts_at ends_at closes_at].all? { |key| timestamp?(slot[key]) }

    Time.iso8601(slot.fetch("starts_at")) < Time.iso8601(slot.fetch("ends_at"))
  end
  private_class_method :valid_fulfillment?

  def self.same_line?(line, source)
    %w[product_name unit_code unit_price_cents line_total_cents price_basis].all? { |key| line[key] == source[key] } &&
      ExactQuantity.parse(line["quantity"]) == ExactQuantity.parse(source["quantity"])
  rescue ExactQuantity::Invalid
    false
  end
  private_class_method :same_line?
end
