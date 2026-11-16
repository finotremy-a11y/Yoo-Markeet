# == Schema Information
#
# Table name: product_moderation_resolutions
#
#  id                           :bigint           not null, primary key
#  category                     :string           not null
#  corrections                  :text
#  decided_at                   :datetime         not null
#  outcome                      :string           not null
#  reason                       :text             not null
#  created_at                   :datetime         not null
#  updated_at                   :datetime         not null
#  actor_id                     :bigint           not null
#  product_id                   :bigint           not null
#  product_moderation_event_id  :bigint           not null
#  product_moderation_review_id :bigint
#  shop_id                      :bigint           not null
#
# Indexes
#
#  idx_on_product_moderation_event_id_5f77a1ae54       (product_moderation_event_id)
#  index_moderation_resolutions_on_review              (product_moderation_review_id) UNIQUE
#  index_product_moderation_resolutions_on_actor_id    (actor_id)
#  index_product_moderation_resolutions_on_decided_at  (decided_at)
#  index_product_moderation_resolutions_on_product_id  (product_id)
#  index_product_moderation_resolutions_on_shop_id     (shop_id)
#
# Foreign Keys
#
#  fk_rails_...  (actor_id => users.id)
#  fk_rails_...  (product_id => products.id)
#  fk_rails_...  (product_moderation_event_id => product_moderation_events.id)
#  fk_rails_...  (product_moderation_review_id => product_moderation_reviews.id)
#  fk_rails_...  (shop_id => shops.id)
#
class ProductModerationResolution < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :product
  belongs_to :product_moderation_review, optional: true
  belongs_to :product_moderation_event
  belongs_to :actor, class_name: "User"

  validates :category, inclusion: { in: ProductModerationEvent::CATEGORIES }
  validates :outcome, inclusion: { in: ProductModerationReviewWorkflow::OUTCOMES }
  validates :reason, presence: true, length: { maximum: 2000 }
  validates :corrections, length: { maximum: 2000 }, allow_nil: true
  validates :decided_at, presence: true
  validate :product_matches_shop

  private
    def product_matches_shop
      errors.add(:product, :invalid) unless product&.shop_id == shop_id
      if product_moderation_review && (product_moderation_review.shop_id != shop_id || product_moderation_review.product_id != product_id)
        errors.add(:product_moderation_review, :invalid)
      end
      if product_moderation_event && (product_moderation_event.shop_id != shop_id || product_moderation_event.product_id != product_id)
        errors.add(:product_moderation_event, :invalid)
      end
    end
end
