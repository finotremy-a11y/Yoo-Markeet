# == Schema Information
#
# Table name: product_favorites
#
#  id         :bigint           not null, primary key
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  product_id :bigint           not null
#  shop_id    :bigint           not null
#  user_id    :bigint           not null
#
# Indexes
#
#  index_product_favorites_on_product_id              (product_id)
#  index_product_favorites_on_shop_id                 (shop_id)
#  index_product_favorites_on_user_id                 (user_id)
#  index_product_favorites_on_user_id_and_product_id  (user_id,product_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (product_id => products.id)
#  fk_rails_...  (shop_id => shops.id)
#  fk_rails_...  (user_id => users.id)
#
class ProductFavorite < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :user
  belongs_to :product

  validate :product_belongs_to_shop

  private
    def product_belongs_to_shop
      errors.add(:product, :invalid) unless product && product.shop_id == shop_id
    end
end
