# == Schema Information
#
# Table name: delivery_notes
#
#  id                       :bigint           not null, primary key
#  anonymized_at            :datetime
#  delivered_at             :datetime         not null
#  snapshot                 :jsonb            not null
#  created_at               :datetime         not null
#  updated_at               :datetime         not null
#  order_event_id           :bigint           not null
#  order_id                 :bigint           not null
#  professional_customer_id :bigint
#  shop_id                  :bigint           not null
#
# Indexes
#
#  index_delivery_notes_monthly_selection            (shop_id,professional_customer_id,delivered_at)
#  index_delivery_notes_on_id_and_shop_id            (id,shop_id) UNIQUE
#  index_delivery_notes_on_order_event_id            (order_event_id) UNIQUE
#  index_delivery_notes_on_order_id                  (order_id) UNIQUE
#  index_delivery_notes_on_professional_customer_id  (professional_customer_id)
#  index_delivery_notes_on_shop_id                   (shop_id)
#
# Foreign Keys
#
#  fk_rails_...  ([order_event_id, shop_id, order_id] => order_events[id, shop_id, order_id])
#  fk_rails_...  ([order_id, shop_id] => orders[id, shop_id])
#  fk_rails_...  ([professional_customer_id, shop_id] => professional_customers[id, shop_id])
#  fk_rails_...  (shop_id => shops.id)
#
class DeliveryNote < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :order
  belongs_to :order_event
  belongs_to :professional_customer, optional: true
  has_many :invoice_draft_deliveries, dependent: :restrict_with_error
  validates :delivered_at, :snapshot, presence: true
  before_update :prevent_changes
  before_destroy :prevent_changes

  scope :purchased_by, ->(user) {
    live = joins(:order).where(orders: { user_id: user.id })
    if BillingFeature.enabled?
      attributed = DeliveryNoteBuyerAttribution.where(user_id: user.id).select(:delivery_note_id)
      live.or(joins(:order).where(orders: { user_id: nil }).where.not(orders: { anonymized_at: nil }).where(id: attributed))
    else
      live
    end
  }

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
          item.attributes.slice("id", "product_name", "unit_code", "unit_price_cents", "line_total_cents",
            "price_basis", "tax_rate_percent", "tax_treatment", "tax_legal_reference")
            .merge("quantity" => item.quantity.to_s("F"), "tax_rate_percent" => item.tax_rate_percent&.to_s("F"),
              "price_rule" => item.price_rule.deep_dup)
        end,
        "subtotal_cents" => order.subtotal_cents, "fee_cents" => order.fee_cents,
        "fee_price_basis" => order.fee_price_basis, "total_cents" => order.total_cents
      }
    end
  end

  private
    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end
