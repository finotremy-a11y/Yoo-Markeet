# == Schema Information
#
# Table name: municipalities
#
#  id           :bigint           not null, primary key
#  code         :string           not null
#  latitude     :decimal(10, 6)   not null
#  longitude    :decimal(10, 6)   not null
#  name         :string           not null
#  postal_codes :jsonb            not null
#  created_at   :datetime         not null
#  updated_at   :datetime         not null
#
# Indexes
#
#  index_municipalities_on_code        (code) UNIQUE
#  index_municipalities_on_lower_name  (lower((name)::text))
#
class Municipality < ApplicationRecord
  validates :code, :name, :latitude, :longitude, presence: true
  validates :code, uniqueness: true, unless: -> { validation_context == :import }
  validates :latitude, numericality: { greater_than_or_equal_to: -90, less_than_or_equal_to: 90 }
  validates :longitude, numericality: { greater_than_or_equal_to: -180, less_than_or_equal_to: 180 }

  def self.matching(city:, postal_code: nil)
    scope = where("lower(name) = lower(?)", city.to_s.strip)
    scope = scope.where("postal_codes @> ?::jsonb", [ postal_code.strip ].to_json) if postal_code.present?
    scope.order(:code)
  end
end
