# == Schema Information
#
# Table name: product_moderation_review_events
#
#  id                           :bigint           not null, primary key
#  deadline_on                  :date
#  event_type                   :string           not null
#  message                      :text
#  notification_delivered_at    :datetime
#  occurred_at                  :datetime         not null
#  outcome                      :string
#  created_at                   :datetime         not null
#  updated_at                   :datetime         not null
#  actor_id                     :bigint
#  product_moderation_review_id :bigint           not null
#  shop_id                      :bigint           not null
#
# Indexes
#
#  index_product_moderation_review_events_on_actor_id  (actor_id)
#  index_product_moderation_review_events_on_shop_id   (shop_id)
#  index_review_events_history                         (product_moderation_review_id,id)
#  index_review_events_on_review_id                    (product_moderation_review_id)
#  index_review_events_pending_notifications           (notification_delivered_at) WHERE ((notification_delivered_at IS NULL) AND ((event_type)::text = ANY ((ARRAY['information_requested'::character varying, 'decided'::character varying])::text[])))
#
# Foreign Keys
#
#  fk_rails_...  (actor_id => users.id)
#  fk_rails_...  (product_moderation_review_id => product_moderation_reviews.id)
#  fk_rails_...  (shop_id => shops.id)
#
class ProductModerationReviewEvent < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :product_moderation_review
  belongs_to :actor, class_name: "User", optional: true

  validates :event_type, inclusion: { in: %w[submitted acknowledged information_requested information_provided priority_changed deadline_extended deadline_notification_delivered decided decision_corrections superseded] }
  validates :message, length: { maximum: 2000 }, allow_nil: true
  validates :occurred_at, presence: true
  validate :review_belongs_to_shop

  def readonly?
    persisted? || super
  end

  private
    def review_belongs_to_shop
      errors.add(:product_moderation_review, :invalid) unless product_moderation_review&.shop_id == shop_id
    end
end
