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
