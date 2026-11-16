# == Schema Information
#
# Table name: stock_movements
#
#  id                   :bigint           not null, primary key
#  movement_type        :string           not null
#  on_hand_delta        :decimal(12, 3)   default(0.0), not null
#  quantity             :decimal(12, 3)   not null
#  reason               :string           not null
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  actor_id             :bigint           not null
#  product_id           :bigint           not null
#  product_inventory_id :bigint           not null
#  shop_id              :bigint           not null
#  stock_reservation_id :bigint
#
# Indexes
#
#  index_stock_movements_on_actor_id              (actor_id)
#  index_stock_movements_on_product_id            (product_id)
#  index_stock_movements_on_product_inventory_id  (product_inventory_id)
#  index_stock_movements_on_shop_id               (shop_id)
#  index_stock_movements_on_shop_product_created  (shop_id,product_id,created_at)
#  index_stock_movements_on_stock_reservation_id  (stock_reservation_id)
#
# Foreign Keys
#
#  fk_rails_...  ([product_id, shop_id] => products[id, shop_id])
#  fk_rails_...  ([product_inventory_id, shop_id, product_id] => product_inventories[id, shop_id, product_id])
#  fk_rails_...  ([stock_reservation_id, shop_id] => stock_reservations[id, shop_id])
#  fk_rails_...  (actor_id => users.id)
#  fk_rails_...  (shop_id => shops.id)
#
class StockMovement < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :product
  belongs_to :product_inventory
  belongs_to :stock_reservation, optional: true
  belongs_to :actor, class_name: "User"

  validates :movement_type, inclusion: { in: %w[receipt correction reservation allocation release fulfillment] }
  validates :quantity, numericality: { greater_than: 0 }
  validates :reason, presence: true, length: { maximum: 500 }
  validate :inventory_and_product_match

  before_update :prevent_changes
  before_destroy :prevent_changes

  private
    def inventory_and_product_match
      errors.add(:product_inventory, :invalid) unless product_inventory &&
        product_inventory.shop_id == shop_id && product_inventory.product_id == product_id
      errors.add(:product, :invalid) unless product && product.shop_id == shop_id
      if stock_reservation && (stock_reservation.shop_id != shop_id || stock_reservation.product_id != product_id)
        errors.add(:stock_reservation, :invalid)
      end
    end

    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end
