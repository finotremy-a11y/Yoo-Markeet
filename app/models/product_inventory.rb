# == Schema Information
#
# Table name: product_inventories
#
#  id                  :bigint           not null, primary key
#  allocated_quantity  :decimal(12, 3)   default(0.0), not null
#  low_stock_threshold :decimal(12, 3)
#  on_hand_quantity    :decimal(12, 3)   default(0.0), not null
#  reserved_quantity   :decimal(12, 3)   default(0.0), not null
#  created_at          :datetime         not null
#  updated_at          :datetime         not null
#  product_id          :bigint           not null
#  shop_id             :bigint           not null
#
# Indexes
#
#  index_product_inventories_on_id_and_shop_id       (id,shop_id) UNIQUE
#  index_product_inventories_on_id_shop_and_product  (id,shop_id,product_id) UNIQUE
#  index_product_inventories_on_product_id           (product_id) UNIQUE
#  index_product_inventories_on_shop_id              (shop_id)
#
# Foreign Keys
#
#  fk_rails_...  ([product_id, shop_id] => products[id, shop_id])
#  fk_rails_...  (shop_id => shops.id)
#
class ProductInventory < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :product
  has_many :stock_reservations, dependent: :restrict_with_error
  has_many :stock_movements, dependent: :restrict_with_error

  validates :on_hand_quantity, :reserved_quantity, :allocated_quantity, numericality: { greater_than_or_equal_to: 0 }
  validates :low_stock_threshold, numericality: { greater_than_or_equal_to: 0 }, allow_nil: true
  validate :commitments_within_stock
  after_update :record_low_stock_notification

  def self.adjust!(product:, quantity:, movement_type:, reason:, actor:)
    raise ArgumentError, "Invalid stock movement" unless %w[receipt correction].include?(movement_type)
    authorize_actor!(product, actor)
    validate_reason!(reason)
    raise ArgumentError, "Resolve the product unit before managing stock" if product.unit_code.blank?
    delta = ExactQuantity.parse(quantity, fractional: UnitOfMeasure.fractional?(product.unit_code), allow_negative: movement_type == "correction")
    raise ArgumentError, "Stock quantity must be nonzero" if delta.zero?
    raise ArgumentError, "Receipt quantity must be positive" if movement_type == "receipt" && !delta.positive?

    transaction do
      inventory = create_or_find_by!(shop_id: product.shop_id, product_id: product.id)
      inventory.with_lock do
        updated_stock = inventory.on_hand_quantity + delta
        if updated_stock.negative? || updated_stock < inventory.reserved_quantity + inventory.allocated_quantity
          raise ActiveRecord::RecordInvalid, inventory
        end
        inventory.update!(on_hand_quantity: updated_stock)
        inventory.stock_movements.create!(
          shop: inventory.shop, product: product, actor: actor, movement_type: movement_type,
          quantity: delta.abs, on_hand_delta: delta, reason: reason.strip
        )
      end
    end
  end

  def self.configure_threshold!(product:, threshold:, actor:)
    authorize_actor!(product, actor)
    raise ArgumentError, "Resolve the product unit before configuring stock alerts" if product.unit_code.blank?
    parsed_threshold = threshold.blank? ? nil : ExactQuantity.parse(threshold, fractional: UnitOfMeasure.fractional?(product.unit_code))

    transaction do
      inventory = create_or_find_by!(shop_id: product.shop_id, product_id: product.id)
      inventory.with_lock { inventory.update!(low_stock_threshold: parsed_threshold) }
    end
  end

  def available_quantity
    on_hand_quantity - reserved_quantity - allocated_quantity
  end

  def low_stock?
    low_stock_threshold.present? && available_quantity <= low_stock_threshold
  end

  def self.authorize_actor!(product, actor)
    unless actor&.active? && Current.session&.user_id == actor.id && ActsAsTenant.current_tenant&.id == product.shop_id &&
        (product.shop.user_id == actor.id || ShopAccess.staff_allows?(user: actor, shop: product.shop, permission: :stock))
      raise Pundit::NotAuthorizedError
    end
  end

  def self.validate_reason!(reason)
    raise ArgumentError, "A reason is required" if reason.to_s.strip.blank? || reason.to_s.length > 500
  end

  private
    def record_low_stock_notification
      return unless low_stock_threshold.present?
      return unless saved_changes.keys.intersect?(%w[on_hand_quantity reserved_quantity allocated_quantity low_stock_threshold])

      previous_values = %w[on_hand_quantity reserved_quantity allocated_quantity].map do |attribute|
        saved_changes[attribute]&.first || public_send(attribute)
      end
      previous_threshold = saved_changes["low_stock_threshold"]&.first
      previous_threshold = low_stock_threshold if previous_threshold.nil? && !saved_changes.key?("low_stock_threshold")
      was_low = previous_threshold.present? &&
        previous_values[0].to_d - previous_values[1].to_d - previous_values[2].to_d <= previous_threshold.to_d
      if !was_low && low_stock?
        ServiceNotificationEvent.record_stock_alerts!(inventory: self, event_key: "stock_threshold:#{SecureRandom.uuid}")
      end
    end

    def commitments_within_stock
      errors.add(:reserved_quantity, :invalid) if reserved_quantity.to_d + allocated_quantity.to_d > on_hand_quantity.to_d
    end
end
