# == Schema Information
#
# Table name: sms_delivery_reconciliation_events
#
#  id                 :bigint           not null, primary key
#  action             :string           not null
#  attestation        :string           not null
#  evidence_reference :string           not null
#  previous_status    :string           not null
#  reason             :string(500)      not null
#  resulting_status   :string           not null
#  created_at         :datetime         not null
#  updated_at         :datetime         not null
#  actor_id           :bigint           not null
#  sms_attempt_id     :bigint           not null
#
# Indexes
#
#  index_sms_delivery_reconciliation_events_history            (sms_attempt_id,created_at,id)
#  index_sms_delivery_reconciliation_events_on_actor_id        (actor_id)
#  index_sms_delivery_reconciliation_events_on_sms_attempt_id  (sms_attempt_id)
#
# Foreign Keys
#
#  fk_rails_...  (actor_id => users.id)
#  fk_rails_...  (sms_attempt_id => sms_attempts.id)
#
class SmsDeliveryReconciliationEvent < ApplicationRecord
  ACTIONS = %w[confirm_delivered confirm_not_charged].freeze
  ATTESTATIONS = %w[provider_delivery_confirmed provider_non_delivery_and_no_charge_confirmed].freeze

  belongs_to :sms_attempt
  belongs_to :actor, class_name: "User"

  validates :action, inclusion: { in: ACTIONS }
  validates :previous_status, inclusion: { in: SmsAttempt::STATUSES }
  validates :resulting_status, inclusion: { in: SmsAttempt::STATUSES }
  validates :attestation, inclusion: { in: ATTESTATIONS }
  validates :reason, presence: true, length: { maximum: 500 }
  validates :evidence_reference, presence: true, length: { maximum: 200 }
  validate :action_matches_attestation
  before_update :prevent_changes
  before_destroy :prevent_changes

  private
    def action_matches_attestation
      expected = {
        "confirm_delivered" => "provider_delivery_confirmed",
        "confirm_not_charged" => "provider_non_delivery_and_no_charge_confirmed"
      }
      errors.add(:attestation, :invalid) unless expected[action] == attestation
      errors.add(:resulting_status, :invalid) unless resulting_status == "reconciled"
    end

    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end
