# == Schema Information
#
# Table name: seller_application_versions
#
#  id                             :bigint           not null, primary key
#  activity_description           :text
#  address_line_1                 :string
#  address_line_2                 :string
#  business_name                  :string
#  city                           :string
#  contact_email                  :string
#  contact_name                   :string
#  contact_phone                  :string
#  document_requirements_snapshot :jsonb            not null
#  postal_code                    :string
#  products_description           :text
#  siret                          :string
#  submitted_at                   :datetime
#  vat_number                     :string
#  version_number                 :integer          not null
#  created_at                     :datetime         not null
#  updated_at                     :datetime         not null
#  activity_id                    :bigint
#  legal_form_id                  :bigint
#  seller_application_id          :bigint           not null
#
# Indexes
#
#  index_seller_application_versions_on_activity_id             (activity_id)
#  index_seller_application_versions_on_application_and_number  (seller_application_id,version_number) UNIQUE
#  index_seller_application_versions_on_legal_form_id           (legal_form_id)
#  index_seller_application_versions_on_seller_application_id   (seller_application_id)
#
# Foreign Keys
#
#  fk_rails_...  (activity_id => seller_application_classifications.id)
#  fk_rails_...  (legal_form_id => seller_application_classifications.id)
#  fk_rails_...  (seller_application_id => seller_applications.id)
#
class SellerApplicationVersion < ApplicationRecord
  belongs_to :seller_application
  belongs_to :legal_form, class_name: "SellerApplicationClassification", optional: true
  belongs_to :activity, class_name: "SellerApplicationClassification", optional: true
  has_many :documents, class_name: "SellerApplicationDocument", dependent: :restrict_with_error
  has_many :events, class_name: "SellerApplicationEvent", dependent: :restrict_with_error

  before_validation :assign_version_number, on: :create

  validates :version_number, numericality: { only_integer: true, greater_than: 0 }, uniqueness: { scope: :seller_application_id }
  validates :siret, format: { with: /\A\d{14}\z/ }, allow_blank: true
  validates :contact_email, length: { maximum: 254 }, format: { with: URI::MailTo::EMAIL_REGEXP }, allow_blank: true
  validates :contact_name, :business_name, length: { maximum: 200 }, allow_blank: true
  validates :contact_phone, length: { maximum: 50 }, allow_blank: true
  validates :vat_number, length: { maximum: 50 }, allow_blank: true
  validates :address_line_1, :address_line_2, :city, length: { maximum: 200 }, allow_blank: true
  validates :postal_code, length: { maximum: 20 }, allow_blank: true
  validates :activity_description, :products_description, length: { maximum: 10_000 }, allow_blank: true
  validate :classification_types_match

  def complete_for_submission?
    valid?
    required_fields = %i[legal_form activity contact_name contact_email business_name siret activity_description address_line_1 postal_code city products_description]
    required_fields.each { |field| errors.add(field, :blank) if public_send(field).blank? }
    unless documents_ready?
      errors.add(:base, :documents_not_ready, message: I18n.t("seller_applications.errors.documents_not_ready"))
    end
    errors.empty?
  end

  def documents_ready?
    return false unless documents.all?(&:clean?)

    required_requirement_ids = if submitted_at.present?
      document_requirements_snapshot.select { |requirement| requirement["required"] }.filter_map { |requirement| requirement["id"] }
    else
      SellerDocumentRequirement.for_version(self).where(required: true).pluck(:id)
    end
    submitted_requirement_ids = documents.where(scan_status: "clean").where.not(seller_document_requirement_id: nil).pluck(:seller_document_requirement_id)
    (required_requirement_ids - submitted_requirement_ids).empty?
  end

  def duplicate_for_revision
    attributes = attributes_for_revision
    seller_application.versions.create!(attributes.merge(version_number: seller_application.versions.maximum(:version_number).to_i + 1))
  end

  def snapshot_document_requirements!
    self.document_requirements_snapshot = SellerDocumentRequirement.for_version(self).map do |requirement|
      { "id" => requirement.id, "name" => requirement.name, "description" => requirement.description, "required" => requirement.required? }
    end
  end

  private
    def assign_version_number
      self.version_number ||= seller_application.versions.maximum(:version_number).to_i + 1
    end

    def attributes_for_revision
      attributes.slice(
        "legal_form_id", "activity_id", "contact_name", "contact_email", "contact_phone", "business_name",
        "siret", "vat_number", "activity_description", "address_line_1", "address_line_2", "postal_code", "city", "products_description"
      )
    end

    def classification_types_match
      if legal_form && (legal_form.classification_type != "legal_form" || (!submitted_at? && !legal_form.active?))
        errors.add(:legal_form, :invalid)
      end
      if activity && (activity.classification_type != "activity" || (!submitted_at? && !activity.active?))
        errors.add(:activity, :invalid)
      end
    end
end
