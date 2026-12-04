class ProductCodeCorrection < ApplicationRecord
  acts_as_tenant :shop
  belongs_to :product
  belongs_to :actor, class_name: "User"

  normalizes :reason, with: ->(reason) { reason.strip }

  validates :previous_code, :new_code, presence: true, format: { with: Product::CODE_PATTERN }
  validates :reason, presence: true, length: { in: 10..500 }
  validates :request_reference, presence: true, uniqueness: true
  validate :product_matches_shop
  validate :codes_are_reserved_for_product
  validate :codes_are_different

  # Instance writes are forbidden after insertion; bulk SQL bypasses model protections.
  def readonly?
    persisted? || super
  end

  def delete
    raise ActiveRecord::ReadOnlyRecord, "#{self.class} is immutable"
  end

  private
    def codes_are_different
      errors.add(:new_code, :invalid) if previous_code == new_code
    end

    def product_matches_shop
      errors.add(:product, :invalid) unless product && product.shop_id == shop_id
    end

    def codes_are_reserved_for_product
      return if shop_id.blank? || product_id.blank?

      [ :previous_code, :new_code ].each do |attribute|
        next if self[attribute].blank?
        next if ProductCodeReservation.exists?(shop_id: shop_id, product_id: product_id, code: self[attribute])

        errors.add(attribute, :invalid)
      end
    end
end
