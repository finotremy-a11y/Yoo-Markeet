# == Schema Information
#
# Table name: shop_follows
#
#  id         :bigint           not null, primary key
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  shop_id    :bigint           not null
#  user_id    :bigint           not null
#
# Indexes
#
#  index_shop_follows_on_shop_id              (shop_id)
#  index_shop_follows_on_user_id              (user_id)
#  index_shop_follows_on_user_id_and_shop_id  (user_id,shop_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (shop_id => shops.id)
#  fk_rails_...  (user_id => users.id)
#
class ShopFollow < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :user
end
