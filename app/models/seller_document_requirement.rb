# == Schema Information
#
# Table name: seller_document_requirements
#
#  id            :bigint           not null, primary key
#  active        :boolean          default(TRUE), not null
#  description   :text             not null
#  name          :string           not null
#  required      :boolean          default(TRUE), not null
#  created_at    :datetime         not null
#  updated_at    :datetime         not null
#  activity_id   :bigint
#  legal_form_id :bigint
#
# Indexes
#
#  index_seller_document_requirements_on_activity_id       (activity_id)
#  index_seller_document_requirements_on_legal_form_id     (legal_form_id)
#  index_seller_document_requirements_on_scope_and_status  (legal_form_id,activity_id,active)
#
# Foreign Keys
#
#  fk_rails_...  (activity_id => seller_application_classifications.id)
#  fk_rails_...  (legal_form_id => seller_application_classifications.id)
#
class SellerDocumentRequirement < ApplicationRecord
  belongs_to :legal_form, class_name: "SellerApplicationClassification", optional: true
  belongs_to :activity, class_name: "SellerApplicationClassification", optional: true
  has_many :documents, class_name: "SellerApplicationDocument", dependent: :restrict_with_error

  validates :name, :description, presence: true
  validates :name, length: { maximum: 120 }
  validate :classification_types_match

  scope :active, -> { where(active: true) }

  def self.for_version(version)
    active.where(legal_form_id: [ nil, version.legal_form_id ], activity_id: [ nil, version.activity_id ])
  end

  private
    def classification_types_match
      errors.add(:legal_form, :invalid) if legal_form && legal_form.classification_type != "legal_form"
      errors.add(:activity, :invalid) if activity && activity.classification_type != "activity"
    end
end
