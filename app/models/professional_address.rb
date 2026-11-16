class ProfessionalAddress < ApplicationRecord
  include ProfessionalRecord

  validates :purpose, inclusion: { in: %w[delivery billing] }
  validates :address, presence: true, length: { maximum: 2000 }
  validates :instructions, length: { maximum: 2000 }
end
