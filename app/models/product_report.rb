# == Schema Information
#
# Table name: product_reports
#
#  id          :bigint           not null, primary key
#  category    :string           not null
#  closed_at   :datetime
#  reason      :text             not null
#  created_at  :datetime         not null
#  updated_at  :datetime         not null
#  product_id  :bigint           not null
#  reporter_id :bigint
#  shop_id     :bigint           not null
#
# Indexes
#
#  index_product_reports_on_closed_at_and_created_at  (closed_at,created_at)
#  index_product_reports_on_product_id                (product_id)
#  index_product_reports_on_reporter_id               (reporter_id)
#  index_product_reports_on_shop_id                   (shop_id)
#
# Foreign Keys
#
#  fk_rails_...  (product_id => products.id)
#  fk_rails_...  (reporter_id => users.id)
#  fk_rails_...  (shop_id => shops.id)
#
class ProductReport < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :product
  belongs_to :reporter, class_name: "User", optional: true

  validates :category, inclusion: { in: ProductModerationEvent::CATEGORIES }
  validates :reason, presence: true, length: { maximum: 2000 }
  validate :product_belongs_to_shop

  private
    def product_belongs_to_shop
      errors.add(:product, :invalid) unless product && product.shop_id == shop_id
    end
end
