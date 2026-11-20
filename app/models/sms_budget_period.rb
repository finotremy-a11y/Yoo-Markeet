# == Schema Information
#
# Table name: sms_budget_periods
#
#  id                 :bigint           not null, primary key
#  approval_reference :string
#  currency           :string(3)        not null
#  ends_at            :datetime         not null
#  global_limit_units :bigint           not null
#  mode               :string           not null
#  number_limit_units :bigint           not null
#  period_key         :string           not null
#  starts_at          :datetime         not null
#  unit_exponent      :integer          not null
#  user_limit_units   :bigint           not null
#  created_at         :datetime         not null
#  updated_at         :datetime         not null
#
# Indexes
#
#  index_sms_budget_periods_on_mode_currency_period  (mode,currency,period_key) UNIQUE
#
class SmsBudgetPeriod < ApplicationRecord
  MODES = %w[test approved].freeze

  has_many :sms_budget_buckets, dependent: :restrict_with_exception
  has_many :sms_budget_reservations, dependent: :restrict_with_exception

  validates :period_key, presence: true, length: { maximum: 100 }
  validates :currency, format: { with: /\A[A-Z]{3}\z/ }
  validates :unit_exponent,
    numericality: { only_integer: true, greater_than_or_equal_to: 0, less_than_or_equal_to: 3 }
  validates :mode, inclusion: { in: MODES }
  validates :starts_at, :ends_at, presence: true
  validates :global_limit_units, :user_limit_units, :number_limit_units,
    numericality: { only_integer: true, greater_than: 0 }
  validates :approval_reference, presence: true, if: -> { mode == "approved" }
  validate :ends_after_start
  before_update :prevent_changes_after_reservation

  private
    def ends_after_start
      errors.add(:ends_at, :invalid) if starts_at && ends_at && ends_at <= starts_at
    end

    def prevent_changes_after_reservation
      return unless sms_budget_reservations.exists?
      return if changes.empty?

      errors.add(:base, :invalid)
      throw :abort
    end
end
