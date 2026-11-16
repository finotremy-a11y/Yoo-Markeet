# == Schema Information
#
# Table name: shop_posts
#
#  id         :bigint           not null, primary key
#  body       :text             not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  shop_id    :bigint           not null
#
# Indexes
#
#  index_shop_posts_on_shop_id                 (shop_id)
#  index_shop_posts_on_shop_id_and_created_at  (shop_id,created_at)
#
# Foreign Keys
#
#  fk_rails_...  (shop_id => shops.id)
#
class ShopPost < ApplicationRecord
  acts_as_tenant :shop

  validates :body, presence: true, length: { maximum: 2000 }
end
