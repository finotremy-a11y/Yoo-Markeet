require "stringio"

class PrivateExportFileUpload
  def self.call!(export:, data:, filename:, content_type:, domain:)
    io = StringIO.new(data)
    blob = ActiveStorage::Blob.build_after_unfurling(io: io, filename: filename,
      content_type: content_type, identify: false, metadata: { analyzed: true })
    export.pending_export_blob = blob
    blob.save!
    export.file.attach(blob)
    blob.upload_without_unfurling(io)
  rescue StandardError => error
    Rails.error.report(error, handled: false, context: { export_domain: domain, operation: "upload" })
    raise
  end
end
