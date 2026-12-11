# == Schema Information
#
# Table name: order_items
#
#  id                   :bigint           not null, primary key
#  line_total_cents     :bigint           not null
#  minimum_quantity     :decimal(12, 3)   not null
#  price_basis          :string
#  price_rule           :jsonb            not null
#  product_name         :string           not null
#  quantity             :decimal(12, 3)   not null
#  quantity_step        :decimal(12, 3)   not null
#  tax_legal_reference  :text
#  tax_rate_percent     :decimal(7, 4)
#  tax_treatment        :string
#  unit_code            :string           not null
#  unit_price_cents     :integer          not null
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  order_id             :bigint           not null
#  product_id           :bigint           not null
#  shop_id              :bigint           not null
#  stock_reservation_id :bigint
#
# Indexes
#
#  index_order_items_on_identity                 (id,shop_id,order_id) UNIQUE
#  index_order_items_on_order_id                 (order_id)
#  index_order_items_on_order_id_and_product_id  (order_id,product_id) UNIQUE
#  index_order_items_on_product_id               (product_id)
#  index_order_items_on_shop_id                  (shop_id)
#  index_order_items_on_stock_reservation_id     (stock_reservation_id)
#  index_order_items_on_unique_reservation       (stock_reservation_id) UNIQUE WHERE (stock_reservation_id IS NOT NULL)
#
# Foreign Keys
#
#  fk_rails_...  ([order_id, shop_id] => orders[id, shop_id])
#  fk_rails_...  ([product_id, shop_id] => products[id, shop_id])
#  fk_rails_...  ([stock_reservation_id, shop_id, product_id] => stock_reservations[id, shop_id, product_id])
#  fk_rails_...  (shop_id => shops.id)
#
class OrderItem < ApplicationRecord
  include FiscalTaxMetadata

  acts_as_tenant :shop

  belongs_to :order
  belongs_to :product
  belongs_to :stock_reservation, optional: true

  validate :associations_match
  validates :price_basis, inclusion: { in: %w[ht ttc] }, allow_nil: true
  before_update :only_attach_reservation
  before_destroy :prevent_changes

  private
    def apply_price_revision!(price_cents, total_cents, rule)
      @price_revision = true
      update!(unit_price_cents: price_cents, line_total_cents: total_cents, price_rule: rule)
    ensure
      @price_revision = false
    end

    def associations_match
      errors.add(:order, :invalid) unless order && order.shop_id == shop_id
      errors.add(:product, :invalid) unless product && product.shop_id == shop_id
      if stock_reservation && (stock_reservation.shop_id != shop_id || stock_reservation.product_id != product_id ||
          stock_reservation.quantity != quantity || stock_reservation.actor_id != order&.user_id)
        errors.add(:stock_reservation, :invalid)
      end
    end

    def only_attach_reservation
      return if @price_revision && (changes_to_save.keys - %w[unit_price_cents line_total_cents price_rule updated_at]).empty?
      return if stock_reservation_id_in_database.nil? && stock_reservation_id.present? &&
        (changes_to_save.keys - %w[stock_reservation_id updated_at]).empty?

      prevent_changes
    end

    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end
