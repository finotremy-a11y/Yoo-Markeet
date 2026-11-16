# == Schema Information
#
# Table name: order_payment_records
#
#  id                  :bigint           not null, primary key
#  action              :string           not null
#  from_payment_status :string           not null
#  occurred_at         :datetime         not null
#  reason              :text
#  to_payment_status   :string           not null
#  created_at          :datetime         not null
#  updated_at          :datetime         not null
#  actor_id            :bigint           not null
#  order_event_id      :bigint           not null
#  order_id            :bigint           not null
#  session_id          :bigint           not null
#  shop_id             :bigint           not null
#
# Indexes
#
#  index_order_payment_records_on_actor_id              (actor_id)
#  index_order_payment_records_on_occurred_at_and_id    (occurred_at,id)
#  index_order_payment_records_on_order_event_id        (order_event_id) UNIQUE
#  index_order_payment_records_on_shop_id               (shop_id)
#  index_order_payment_records_on_shop_id_and_order_id  (shop_id,order_id)
#
# Foreign Keys
#
#  fk_order_payment_records_event_identity  ([order_event_id, shop_id, order_id] => order_events[id, shop_id, order_id])
#  fk_rails_...                             ([order_id, shop_id] => orders[id, shop_id])
#  fk_rails_...                             (actor_id => users.id)
#  fk_rails_...                             (shop_id => shops.id)
#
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
