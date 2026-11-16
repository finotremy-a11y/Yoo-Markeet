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
