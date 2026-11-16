# == Schema Information
#
# Table name: anonymized_moderation_decisions
#
#  id            :bigint           not null, primary key
#  category      :string           not null
#  decision      :string           not null
#  occurred_year :integer          not null
#  created_at    :datetime         not null
#  updated_at    :datetime         not null
#
class AnonymizedModerationDecision < ApplicationRecord
  validates :category, :decision, :occurred_year, presence: true
end
