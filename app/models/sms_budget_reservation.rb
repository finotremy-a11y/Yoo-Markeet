# == Schema Information
#
# Table name: sms_budget_reservations
#
#  id                   :bigint           not null, primary key
#  amount_units         :bigint           not null
#  idempotency_key      :string           not null
#  phone_digest         :string           not null
#  status               :string           default("reserved"), not null
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  sms_budget_period_id :bigint           not null
#  user_id              :bigint           not null
#
# Indexes
#
#  index_sms_budget_reservations_on_idempotency_key       (idempotency_key) UNIQUE
#  index_sms_budget_reservations_on_period_user_status    (sms_budget_period_id,user_id,status)
#  index_sms_budget_reservations_on_sms_budget_period_id  (sms_budget_period_id)
#  index_sms_budget_reservations_on_user_id               (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (sms_budget_period_id => sms_budget_periods.id)
#  fk_rails_...  (user_id => users.id)
#
class SmsBudgetReservation < ApplicationRecord
  STATUSES = %w[reserved uncertain committed released].freeze

  belongs_to :sms_budget_period
  belongs_to :user
  has_many :sms_attempts, dependent: :restrict_with_exception

  validates :idempotency_key, presence: true, length: { maximum: 128 }
  validates :phone_digest, format: { with: /\A[0-9a-f]{64}\z/ }
  validates :amount_units, numericality: { only_integer: true, greater_than: 0 }
  validates :status, inclusion: { in: STATUSES }
end
