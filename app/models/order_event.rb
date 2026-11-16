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
