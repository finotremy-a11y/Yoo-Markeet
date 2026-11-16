# == Schema Information
#
# Table name: seller_application_documents
#
#  id                             :bigint           not null, primary key
#  requirement_name               :string           not null
#  scan_result                    :string
#  scan_status                    :string           default("pending"), not null
#  scanned_at                     :datetime
#  created_at                     :datetime         not null
#  updated_at                     :datetime         not null
#  replaces_document_id           :bigint
#  seller_application_version_id  :bigint           not null
#  seller_document_requirement_id :bigint
#
# Indexes
#
#  idx_on_seller_document_requirement_id_badd096c06  (seller_document_requirement_id)
#  index_seller_documents_on_replacement             (replaces_document_id) UNIQUE WHERE (replaces_document_id IS NOT NULL)
#  index_seller_documents_on_version                 (seller_application_version_id)
#
# Foreign Keys
#
#  fk_rails_...  (replaces_document_id => seller_application_documents.id)
#  fk_rails_...  (seller_application_version_id => seller_application_versions.id)
#  fk_rails_...  (seller_document_requirement_id => seller_document_requirements.id)
#
class SellerApplicationDocument < ApplicationRecord
  ALLOWED_CONTENT_TYPES = %w[application/pdf image/jpeg image/png].freeze
  MAX_FILE_SIZE = 15.megabytes

  belongs_to :seller_application_version
  belongs_to :seller_document_requirement, optional: true
  belongs_to :replaces_document, class_name: "SellerApplicationDocument", optional: true
  has_one_attached :file

  validates :requirement_name, presence: true, length: { maximum: 120 }
  validates :scan_status, inclusion: { in: %w[pending clean rejected] }
  validate :file_is_safe, on: :create
  validate :replacement_matches_original, if: :replaces_document

  def clean?
    scan_status == "clean" && file.attached?
  end

  private
    def replacement_matches_original
      original = replaces_document
      unless original.persisted? && original.clean? && original.seller_application_version_id == seller_application_version_id &&
          original.seller_document_requirement_id == seller_document_requirement_id
        errors.add(:replaces_document, :invalid)
      end
    end

    def actual_content_type
      attachable = attachment_changes["file"]&.attachable
      return Marcel::MimeType.for(attachable.download) if attachable.is_a?(ActiveStorage::Blob)

      io = if attachable.is_a?(Hash)
        attachable[:io] || attachable["io"]
      elsif attachable.respond_to?(:tempfile)
        attachable.tempfile
      elsif attachable.respond_to?(:read)
        attachable
      end
      return unless io

      position = io.pos if io.respond_to?(:pos)
      detected_content_type = Marcel::MimeType.for(io)
      io.seek(position) if position
      detected_content_type
    end

    def file_is_safe
      unless file.attached?
        errors.add(:file, :blank)
        return
      end

      blob = file.blob
      if blob.byte_size > MAX_FILE_SIZE
        errors.add(:file, message: I18n.t("seller_applications.errors.file_too_large"))
        return
      end

      detected_content_type = actual_content_type
      unless ALLOWED_CONTENT_TYPES.include?(detected_content_type) && blob.content_type == detected_content_type
        errors.add(:file, message: I18n.t("seller_applications.errors.file_type_invalid"))
      end
    end
end
