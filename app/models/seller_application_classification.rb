# == Schema Information
#
# Table name: seller_application_classifications
#
#  id                  :bigint           not null, primary key
#  active              :boolean          default(TRUE), not null
#  classification_type :string           not null
#  name                :string           not null
#  created_at          :datetime         not null
#  updated_at          :datetime         not null
#
# Indexes
#
#  idx_on_classification_type_active_cb5b8d9da2               (classification_type,active)
#  index_seller_application_classifications_on_type_and_name  (classification_type,name) UNIQUE
#
class SellerApplicationClassification < ApplicationRecord
  TYPES = %w[legal_form activity].freeze

  has_many :legal_form_requirements, class_name: "SellerDocumentRequirement", foreign_key: :legal_form_id, dependent: :restrict_with_error
  has_many :activity_requirements, class_name: "SellerDocumentRequirement", foreign_key: :activity_id, dependent: :restrict_with_error
  has_many :application_versions_as_legal_form, class_name: "SellerApplicationVersion", foreign_key: :legal_form_id, dependent: :restrict_with_error
  has_many :application_versions_as_activity, class_name: "SellerApplicationVersion", foreign_key: :activity_id, dependent: :restrict_with_error

  validates :classification_type, inclusion: { in: TYPES }
  validates :name, presence: true, length: { maximum: 120 }, uniqueness: { scope: :classification_type, case_sensitive: false }

  scope :active, -> { where(active: true) }
  scope :of_type, ->(type) { where(classification_type: type) }
end
