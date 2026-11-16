class DeliveryNote < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :order
  belongs_to :order_event
  belongs_to :professional_customer, optional: true
  validates :delivered_at, :snapshot, presence: true
  before_update :prevent_changes
  before_destroy :prevent_changes

  def self.capture!(event)
    order = event.order
    return unless event.action == "deliver" && order.professional_customer_id

    create_or_find_by!(shop: order.shop, order: order) do |note|
      note.order_event = event
      note.professional_customer_id = order.professional_customer_id
      note.delivered_at = event.created_at
      note.snapshot = {
        "professional" => order.summary.fetch("professional").deep_dup,
        "fulfillment" => order.effective_fulfillment.deep_dup,
        "fulfillment_at" => order.confirmed_fulfillment_at.iso8601(6),
        "items" => order.order_items.order(:id).map do |item|
          item.attributes.slice("id", "product_name", "unit_code", "unit_price_cents", "line_total_cents")
            .merge("quantity" => item.quantity.to_s("F"))
        end,
        "subtotal_cents" => order.subtotal_cents, "fee_cents" => order.fee_cents, "total_cents" => order.total_cents
      }
    end
  end

  private
    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end
