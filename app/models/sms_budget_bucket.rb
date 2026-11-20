# == Schema Information
#
# Table name: sms_budget_buckets
#
#  id                   :bigint           not null, primary key
#  committed_units      :bigint           default(0), not null
#  limit_units          :bigint           not null
#  reserved_units       :bigint           default(0), not null
#  scope_key            :string           not null
#  scope_kind           :string           not null
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  sms_budget_period_id :bigint           not null
#
# Indexes
#
#  index_sms_budget_buckets_on_period_scope          (sms_budget_period_id,scope_kind,scope_key) UNIQUE
#  index_sms_budget_buckets_on_sms_budget_period_id  (sms_budget_period_id)
#
# Foreign Keys
#
#  fk_rails_...  (sms_budget_period_id => sms_budget_periods.id)
#
class SmsBudgetBucket < ApplicationRecord
  SCOPE_KINDS = %w[global user number].freeze

  belongs_to :sms_budget_period

  validates :scope_kind, inclusion: { in: SCOPE_KINDS }
  validates :scope_key, presence: true, length: { maximum: 128 }
  validates :limit_units, numericality: { only_integer: true, greater_than: 0 }
  validates :reserved_units, :committed_units, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validate :total_within_limit

  private
    def total_within_limit
      return unless limit_units && reserved_units && committed_units
      return if reserved_units + committed_units <= limit_units

      errors.add(:base, :invalid)
    end
end
