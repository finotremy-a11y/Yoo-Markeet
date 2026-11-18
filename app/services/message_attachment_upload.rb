class MessageAttachmentUpload
  class InvalidUpload < StandardError; end
  class LimitReached < StandardError; end

  MIME_EXTENSIONS = {
    "application/pdf" => [ ".pdf" ],
    "image/jpeg" => [ ".jpg", ".jpeg" ],
    "image/png" => [ ".png" ]
  }.freeze

  def self.call(message:, uploads:)
    raise InvalidUpload unless uploads.is_a?(Array)
    raise LimitReached if uploads.length > MessageAttachment::MAX_ATTACHMENTS

    existing_count = message.message_attachments.count
    raise LimitReached if existing_count + uploads.length > MessageAttachment::MAX_ATTACHMENTS

    MessageAttachment.transaction(requires_new: true) do
      uploads.each_with_index.map do |upload, index|
        type, extension = validate_upload!(upload)
        io = upload.tempfile
        io.rewind
        blob = ActiveStorage::Blob.create_after_unfurling!(
          io: io,
          filename: "piece-jointe#{extension}",
          content_type: type,
          identify: false
        )
        ActiveRecord::Base.current_transaction.after_rollback do
          blob.service.delete(blob.key)
        end

        io.rewind
        blob.upload_without_unfurling(io)
        MessageAttachment.create!(
          message:,
          blob:,
          position: existing_count + index + 1,
          scan_status: "pending"
        )
      end
    end
  end

  def self.validate_upload!(upload)
    raise InvalidUpload unless upload.is_a?(ActionDispatch::Http::UploadedFile)
    raise InvalidUpload unless upload.size.between?(1, MessageAttachment::MAX_FILE_SIZE)

    extension = File.extname(upload.original_filename.to_s).downcase
    io = upload.tempfile
    io.rewind
    detected_type = Marcel::MimeType.for(io, name: nil)
    io.rewind
    extensions = MIME_EXTENSIONS[detected_type]
    raise InvalidUpload unless extensions&.include?(extension)

    [ detected_type, extension == ".jpeg" ? ".jpg" : extension ]
  end
  private_class_method :validate_upload!
end
