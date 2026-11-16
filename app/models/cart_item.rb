# == Schema Information
#
# Table name: cart_items
#
#  id         :bigint           not null, primary key
#  quantity   :decimal(, )      not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  cart_id    :bigint           not null
#  product_id :bigint           not null
#  shop_id    :bigint           not null
#
# Indexes
#
#  index_cart_items_on_cart_id                 (cart_id)
#  index_cart_items_on_cart_id_and_product_id  (cart_id,product_id) UNIQUE
#  index_cart_items_on_product_id              (product_id)
#  index_cart_items_on_shop_id                 (shop_id)
#
# Foreign Keys
#
#  fk_rails_...  ([cart_id, shop_id] => carts[id, shop_id]) ON DELETE => cascade
#  fk_rails_...  ([product_id, shop_id] => products[id, shop_id])
#  fk_rails_...  (shop_id => shops.id)
#
class CartItem < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :cart
  belongs_to :product

  validates :product_id, uniqueness: { scope: :cart_id }
  validate :associations_match_shop
  validate :valid_product_quantity

  def quantity=(value)
    super(ExactQuantity.parse(value).to_s("F"))
  rescue ExactQuantity::Invalid
    super(nil)
  end

  private
    def associations_match_shop
      errors.add(:cart, :invalid) unless cart && cart.shop_id == shop_id
      errors.add(:product, :invalid) unless product && product.shop_id == shop_id
    end

    def valid_product_quantity
      errors.add(:quantity, :invalid) unless product && quantity && product.order_quantity_valid?(quantity)
    end
end
