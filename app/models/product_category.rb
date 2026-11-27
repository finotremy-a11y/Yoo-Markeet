# == Schema Information
#
# Table name: product_categories
#
#  id          :bigint           not null, primary key
#  archived_at :datetime
#  name        :string(200)      not null
#  created_at  :datetime         not null
#  updated_at  :datetime         not null
#
# Indexes
#
#  index_product_categories_on_archived_at  (archived_at)
#  index_product_categories_on_lower_name   (lower((name)::text)) UNIQUE
#
class ProductCategory < ApplicationRecord
  has_many :products

  normalizes :name, with: ->(name) { name.strip }
  validates :name, presence: true, length: { maximum: 200 }, uniqueness: { case_sensitive: false }

  scope :active, -> { where(archived_at: nil) }

  before_destroy :require_archival

  private
    def require_archival
      errors.add(:base, :archive_instead)
      throw :abort
    end
end
