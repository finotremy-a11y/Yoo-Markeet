require "digest"

class BillingDocumentFileArchive
  MAX_BYTES = 10 * 1024 * 1024
  TYPES = { "specimen_pdf" => "application/pdf", "original_pdf" => "application/pdf",
    "synthetic_original_pdf" => "application/pdf", "definitive_original_pdf" => "application/pdf",
    "synthetic_payload" => "application/octet-stream" }.freeze

  class InvalidFile < StandardError; end
  class FileTooLarge < StandardError; end
  class MissingFile < StandardError; end
  class IntegrityError < StandardError; end

  def self.persist!(document:, kind:, producer:)
    raise ArgumentError unless TYPES.key?(kind)

    if document.previously_new_record?
      raise InvalidFile unless producer

      bytes = producer.call(document)
      validate!(bytes)
      bytes = bytes.b.dup.freeze
      BillingDocumentFile.create!(shop_id: document.shop_id, billing_document: document, kind:,
        media_type: TYPES.fetch(kind), content: bytes, byte_size: bytes.bytesize,
        sha256: Digest::SHA256.hexdigest(bytes), created_at: Time.current)
    else
      file = BillingDocumentFile.find_by(billing_document: document, kind:)
      raise MissingFile unless file

      file.verified_bytes!
      file
    end
  end
  private_class_method :persist!

  def self.validate!(bytes)
    raise InvalidFile unless bytes.is_a?(String) && bytes.bytesize.positive?
    raise FileTooLarge if bytes.bytesize > MAX_BYTES
  end
  private_class_method :validate!
end
