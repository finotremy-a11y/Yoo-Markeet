# == Schema Information
#
# Table name: product_moderation_events
#
#  id                        :bigint           not null, primary key
#  category                  :string           not null
#  closed_at                 :datetime
#  corrections               :text             not null
#  measure                   :string           not null
#  notification_delivered_at :datetime
#  reason                    :text             not null
#  created_at                :datetime         not null
#  updated_at                :datetime         not null
#  actor_id                  :bigint           not null
#  product_id                :bigint           not null
#  shop_id                   :bigint           not null
#
# Indexes
#
#  index_moderation_events_pending_notifications                 (notification_delivered_at) WHERE (notification_delivered_at IS NULL)
#  index_product_moderation_events_on_actor_id                   (actor_id)
#  index_product_moderation_events_on_closed_at                  (closed_at)
#  index_product_moderation_events_on_product_id                 (product_id)
#  index_product_moderation_events_on_product_id_and_created_at  (product_id,created_at)
#  index_product_moderation_events_on_shop_id                    (shop_id)
#
# Foreign Keys
#
#  fk_rails_...  (actor_id => users.id)
#  fk_rails_...  (product_id => products.id)
#  fk_rails_...  (shop_id => shops.id)
#
class ProductModerationEvent < ApplicationRecord
  acts_as_tenant :shop

  MEASURES = %w[correction_requested suspended].freeze
  CATEGORIES = %w[incomplete_or_misleading prohibited_or_risky third_party_rights legal_or_platform_rules].freeze

  belongs_to :product
  belongs_to :actor, class_name: "User"

  validates :measure, inclusion: { in: MEASURES }
  validates :category, inclusion: { in: CATEGORIES }
  validates :reason, :corrections, presence: true, length: { maximum: 2000 }
  validate :product_belongs_to_shop

  private
    def product_belongs_to_shop
      errors.add(:product, :invalid) unless product && product.shop_id == shop_id
    end
end
