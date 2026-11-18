class PurgeMessageAttachmentBlobJob < ApplicationJob
  queue_as :default

  def perform(blob_id)
    return if MessageAttachment.exists?(blob_id:)

    ActiveStorage::Blob.find_by(id: blob_id)&.purge
  end
end
