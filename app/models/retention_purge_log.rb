# == Schema Information
#
# Table name: retention_purge_logs
#
#  id           :bigint           not null, primary key
#  category     :string           not null
#  held_count   :integer          default(0), not null
#  purged_count :integer          default(0), not null
#  ran_at       :datetime         not null
#  created_at   :datetime         not null
#  updated_at   :datetime         not null
#
# Indexes
#
#  index_retention_purge_logs_on_category_and_ran_at  (category,ran_at)
#  index_retention_purge_logs_on_ran_at               (ran_at)
#
# Counters only: a purge log never stores personal data or record identifiers.
class RetentionPurgeLog < ApplicationRecord
  validates :category, :ran_at, presence: true
  validates :purged_count, :held_count, numericality: { greater_than_or_equal_to: 0, only_integer: true }
end
