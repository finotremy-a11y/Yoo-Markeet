require "bigdecimal"
require_relative "../app/services/exact_quantity"

# Exact line comparison only; this does not establish a delivery or its proof.
module BillingB2bDeliveryQuantities
  class Invalid < StandardError; end

  MAX_ID = 9_223_372_036_854_775_807

  def self.normalize!(items)
    raise Invalid, "A nonempty line set is required" unless items.is_a?(Array) && !items.empty?

    normalized = items.map do |item|
      unless item.is_a?(Hash) && item.keys.sort_by(&:to_s) == %i[order_item_id quantity] &&
          item[:order_item_id].is_a?(Integer) && item[:order_item_id].between?(1, MAX_ID)
        raise Invalid, "Invalid line identity"
      end

      begin
        quantity = ExactQuantity.parse(item[:quantity])
      rescue ExactQuantity::Invalid => error
        raise Invalid, "Invalid quantity", cause: error
      end
      raise Invalid, "Invalid quantity" unless quantity.positive?

      { order_item_id: item[:order_item_id], quantity: quantity.to_s("F") }
    end.sort_by { |item| item.fetch(:order_item_id) }
    ids = normalized.map { |item| item.fetch(:order_item_id) }
    raise Invalid, "Duplicate lines" unless ids.uniq.size == ids.size

    normalized
  end

  def self.validate_complete!(ordered:, accepted:)
    expected = normalize!(ordered)
    actual = normalize!(accepted)
    raise Invalid, "Accepted quantities must match every ordered line" unless actual == expected

    actual
  end
end
