class OrderItem < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :order
  belongs_to :product
  belongs_to :stock_reservation, optional: true

  validate :associations_match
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
