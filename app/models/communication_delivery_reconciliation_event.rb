# == Schema Information
#
# Table name: communication_delivery_reconciliation_events
#
#  id                         :bigint           not null, primary key
#  action                     :string           not null
#  previous_status            :string           not null
#  reason                     :string(500)      not null
#  resulting_status           :string           not null
#  created_at                 :datetime         not null
#  updated_at                 :datetime         not null
#  actor_id                   :bigint           not null
#  communication_recipient_id :bigint           not null
#  shop_id                    :bigint
#
# Indexes
#
#  idx_on_communication_recipient_id_dd651f1839                    (communication_recipient_id)
#  index_communication_delivery_reconciliation_events_for_history  (communication_recipient_id,created_at,id)
#  index_communication_delivery_reconciliation_events_on_actor_id  (actor_id)
#  index_communication_delivery_reconciliation_events_on_shop_id   (shop_id)
#
# Foreign Keys
#
#  fk_communication_delivery_reconciliation_recipient_shop  ([communication_recipient_id, shop_id] => communication_recipients[id, shop_id])
#  fk_rails_...                                             (actor_id => users.id)
#  fk_rails_...                                             (communication_recipient_id => communication_recipients.id)
#  fk_rails_...                                             (shop_id => shops.id)
#
class CommunicationDeliveryReconciliationEvent < ApplicationRecord
  ACTIONS = %w[confirm_delivered replay_confirmed_not_delivered].freeze

  belongs_to :communication_recipient
  belongs_to :actor, class_name: "User"
  belongs_to :shop, optional: true

  validates :action, inclusion: { in: ACTIONS }
  validates :previous_status, inclusion: { in: %w[unknown] }
  validates :resulting_status, inclusion: { in: %w[sent pending] }
  validates :reason, presence: true, length: { maximum: 500 }
  validate :result_matches_action
  before_update :prevent_changes
  before_destroy :prevent_changes

  private
    def result_matches_action
      expected = { "confirm_delivered" => "sent", "replay_confirmed_not_delivered" => "pending" }
      errors.add(:resulting_status, :invalid) unless expected[action] == resulting_status
    end

    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end
