# == Schema Information
#
# Table name: order_events
#
#  id                            :bigint           not null, primary key
#  action                        :string           not null
#  actor_role                    :string           not null
#  from_status                   :string
#  idempotency_key               :string
#  notification_recorded_at      :datetime
#  operation                     :jsonb            not null
#  reason                        :text
#  reason_code                   :string
#  to_status                     :string           not null
#  created_at                    :datetime         not null
#  updated_at                    :datetime         not null
#  actor_id                      :bigint
#  order_cancellation_request_id :bigint
#  order_fulfillment_proposal_id :bigint
#  order_id                      :bigint           not null
#  order_price_proposal_id       :bigint
#  session_id                    :bigint
#  shop_id                       :bigint           not null
#
# Indexes
#
#  index_order_events_on_actor_id                       (actor_id)
#  index_order_events_on_identity                       (id,shop_id,order_id) UNIQUE
#  index_order_events_on_operation_key                  (order_id,idempotency_key) UNIQUE WHERE (idempotency_key IS NOT NULL)
#  index_order_events_on_order_cancellation_request_id  (order_cancellation_request_id)
#  index_order_events_on_order_fulfillment_proposal_id  (order_fulfillment_proposal_id)
#  index_order_events_on_order_id                       (order_id)
#  index_order_events_on_order_price_proposal_id        (order_price_proposal_id)
#  index_order_events_on_shop_id                        (shop_id)
#  index_order_events_pending_notifications             (created_at,id) WHERE (notification_recorded_at IS NULL)
#
# Foreign Keys
#
#  fk_order_events_cancellation_identity    ([order_cancellation_request_id, shop_id, order_id] => order_cancellation_requests[id, shop_id, order_id])
#  fk_order_events_fulfillment_proposal     ([order_fulfillment_proposal_id, shop_id, order_id] => order_fulfillment_proposals[id, shop_id, order_id])
#  fk_order_events_price_proposal_identity  ([order_price_proposal_id, shop_id, order_id] => order_price_proposals[id, shop_id, order_id])
#  fk_rails_...                             ([order_id, shop_id] => orders[id, shop_id])
#  fk_rails_...                             (actor_id => users.id)
#  fk_rails_...                             (shop_id => shops.id)
#
class OrderEvent < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :order
  belongs_to :actor, class_name: "User"
  belongs_to :order_cancellation_request, optional: true
  belongs_to :order_price_proposal, optional: true
  belongs_to :order_fulfillment_proposal, optional: true

  validates :actor_role, inclusion: { in: %w[buyer seller] }
  validates :action, :to_status, :session_id, presence: true
  validates :idempotency_key, length: { maximum: 128 }, allow_nil: true
  validate :associations_match
  before_update :prevent_changes
  before_destroy :prevent_changes

  private
    def associations_match
      errors.add(:order, :invalid) unless order && order.shop_id == shop_id
      if order_cancellation_request &&
          (order_cancellation_request.shop_id != shop_id || order_cancellation_request.order_id != order_id)
        errors.add(:order_cancellation_request, :invalid)
      end
      if order_price_proposal && (order_price_proposal.shop_id != shop_id || order_price_proposal.order_id != order_id)
        errors.add(:order_price_proposal, :invalid)
      end
      if order_fulfillment_proposal && (order_fulfillment_proposal.shop_id != shop_id || order_fulfillment_proposal.order_id != order_id)
        errors.add(:order_fulfillment_proposal, :invalid)
      end
    end

    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end
