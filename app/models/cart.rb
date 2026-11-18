# == Schema Information
#
# Table name: carts
#
#  id                       :bigint           not null, primary key
#  created_at               :datetime         not null
#  updated_at               :datetime         not null
#  billing_contact_id       :bigint
#  delivery_contact_id      :bigint
#  group_delivery_id        :bigint
#  ordering_contact_id      :bigint
#  professional_customer_id :bigint
#  shop_id                  :bigint           not null
#  user_id                  :bigint           not null
#
# Indexes
#
#  index_carts_on_billing_contact_id        (billing_contact_id)
#  index_carts_on_delivery_contact_id       (delivery_contact_id)
#  index_carts_on_group_delivery_id         (group_delivery_id)
#  index_carts_on_id_and_shop_id            (id,shop_id) UNIQUE
#  index_carts_on_ordering_contact_id       (ordering_contact_id)
#  index_carts_on_professional_customer_id  (professional_customer_id)
#  index_carts_on_shop_id                   (shop_id)
#  index_carts_on_shop_id_and_user_id       (shop_id,user_id) UNIQUE
#  index_carts_on_user_id                   (user_id)
#
# Foreign Keys
#
#  fk_rails_...  ([billing_contact_id, shop_id, professional_customer_id] => professional_contacts[id, shop_id, professional_customer_id])
#  fk_rails_...  ([delivery_contact_id, shop_id, professional_customer_id] => professional_contacts[id, shop_id, professional_customer_id])
#  fk_rails_...  ([group_delivery_id, shop_id] => group_deliveries[id, shop_id])
#  fk_rails_...  ([ordering_contact_id, shop_id, professional_customer_id] => professional_contacts[id, shop_id, professional_customer_id])
#  fk_rails_...  ([professional_customer_id, shop_id] => professional_customers[id, shop_id])
#  fk_rails_...  (shop_id => shops.id)
#  fk_rails_...  (user_id => users.id)
#
class Cart < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :user
  has_many :cart_items, dependent: :delete_all
  belongs_to :professional_customer, optional: true
  belongs_to :group_delivery, optional: true

  validates :user_id, uniqueness: { scope: :shop_id }
  validate :user_is_active
  validate :professional_customer_matches_shop
  validate :group_delivery_matches_shop

  private
    def group_delivery_matches_shop
      return if group_delivery_id.nil?

      errors.add(:group_delivery, :invalid) unless group_delivery&.shop_id == shop_id
    end

    def professional_customer_matches_shop
      return if professional_customer_id.nil?

      errors.add(:professional_customer, :invalid) unless professional_customer&.shop_id == shop_id
    end

    def user_is_active
      errors.add(:user, :invalid) unless user&.active?
    end
end
