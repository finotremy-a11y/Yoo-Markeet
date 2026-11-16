class OrderPaymentRecord < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :order
  belongs_to :order_event
  belongs_to :actor, class_name: "User"

  before_update :prevent_changes
  before_destroy :prevent_changes

  def self.capture!(event)
    return unless %w[mark_paid correct_payment].include?(event.action)
    existing = find_by(order_event_id: event.id, shop_id: event.shop_id, order_id: event.order_id)
    return existing if existing

    create_or_find_by!(shop_id: event.shop_id, order_id: event.order_id, order_event_id: event.id) do |record|
      record.actor_id = event.actor_id
      record.session_id = event.session_id
      record.action = event.action
      record.from_payment_status = event.operation.fetch("from_payment_status")
      record.to_payment_status = event.operation.fetch("to_payment_status")
      record.reason = event.reason
      record.occurred_at = event.created_at
    end
  end

  private
    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end
