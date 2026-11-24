class ShopMediaUpload
  class InvalidUpload < StandardError; end
  class LimitReached < StandardError; end

  def self.call(shop:, product:, kind:, upload:, user:, alt_text:)
    raise InvalidUpload unless upload.is_a?(ActionDispatch::Http::UploadedFile)
    raise InvalidUpload unless ShopMedia::KINDS.include?(kind)
    raise InvalidUpload unless upload.size.between?(1, ShopMedia::MAX_FILE_SIZE)
    raise InvalidUpload unless alt_text.is_a?(String) && alt_text.strip.present? && alt_text.length <= 200

    io = upload.tempfile
    io.rewind
    type = Marcel::MimeType.for(io)
    io.rewind
    raise InvalidUpload unless ShopMedia::ALLOWED_CONTENT_TYPES.include?(type) && upload.content_type == type

    blob = User.transaction do
      ShopSelection.lock_current_context!(user:)
      shop.lock!
      user.reload
      candidate = ShopMedia.new(shop:, product:, kind:, alt_text: alt_text.strip)
      raise Pundit::NotAuthorizedError unless ShopMediaPolicy.new(user, candidate).create?

      ActiveStorage::Blob.create_after_unfurling!(
        io: io, filename: type == "image/png" ? "image.png" : "image.jpg", content_type: type, identify: false
      )
    end
    media = nil
    begin
      blob.upload_without_unfurling(io)
      User.transaction do
        ShopSelection.lock_current_context!(user:)
        shop.lock!
        user.reload
        media = ShopMedia.new(shop: shop, product: product, kind: kind, blob: blob, alt_text: alt_text.strip)
        raise Pundit::NotAuthorizedError unless ShopMediaPolicy.new(user, media).create?

        existing = ShopMedia.where(kind: kind, product_id: product&.id).where.not(scan_status: "rejected").count
        raise LimitReached if existing >= ShopMedia::LIMITS.fetch(kind)

        media.save!
      end
      media
    ensure
      blob.purge unless media&.persisted?
    end
  end
end
