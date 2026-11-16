class ProductReviewAttachmentUpload
  class InvalidUpload < StandardError; end

  def self.call(review:, upload:)
    raise InvalidUpload unless upload.is_a?(ActionDispatch::Http::UploadedFile)
    raise InvalidUpload unless upload.size.between?(1, SellerApplicationDocument::MAX_FILE_SIZE)

    io = upload.tempfile
    io.rewind
    type = Marcel::MimeType.for(io)
    io.rewind
    raise InvalidUpload unless SellerApplicationDocument::ALLOWED_CONTENT_TYPES.include?(type) && upload.content_type == type

    blob = ActiveStorage::Blob.create_after_unfurling!(io: io, filename: upload.original_filename, content_type: type, identify: false)
    attachment = nil
    begin
      blob.upload_without_unfurling(io)
      attachment = ProductReviewAttachment.create!(shop: review.shop, product_moderation_review: review, blob: blob)
      attachment
    ensure
      blob.purge unless attachment&.persisted?
    end
  end
end
