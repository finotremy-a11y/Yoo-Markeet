class Cart < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :user
  has_many :cart_items, dependent: :delete_all
  belongs_to :professional_customer, optional: true

  validates :user_id, uniqueness: { scope: :shop_id }
  validate :user_is_active
  validate :professional_customer_matches_shop

  private
    def professional_customer_matches_shop
      return if professional_customer_id.nil?

      errors.add(:professional_customer, :invalid) unless professional_customer&.shop_id == shop_id
    end

    def user_is_active
      errors.add(:user, :invalid) unless user&.active?
    end
end
