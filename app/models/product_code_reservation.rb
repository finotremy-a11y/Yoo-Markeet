class ProductCodeReservation < ApplicationRecord
  UNIQUE_INDEX = "index_code_reservations_on_shop_and_code"

  acts_as_tenant :shop
  belongs_to :product

  validates :code, presence: true, format: { with: Product::CODE_PATTERN }
  validates :code, uniqueness: { scope: :shop_id }
  validate :product_matches_shop

  # Instance writes are forbidden after insertion; bulk SQL bypasses model protections.
  def readonly?
    persisted? || super
  end

  def delete
    raise ActiveRecord::ReadOnlyRecord, "#{self.class} is immutable"
  end

  private
    def product_matches_shop
      errors.add(:product, :invalid) unless product && product.shop_id == shop_id
    end
end
