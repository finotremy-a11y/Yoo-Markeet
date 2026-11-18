class MessageAttachment < ApplicationRecord
  MAX_ATTACHMENTS = 3
  MAX_FILE_SIZE = 10.megabytes
  ALLOWED_CONTENT_TYPES = %w[application/pdf image/jpeg image/png].freeze

  belongs_to :message
  belongs_to :blob, class_name: "ActiveStorage::Blob", optional: true

  validates :position, inclusion: { in: 1..MAX_ATTACHMENTS }
  validates :scan_status, inclusion: { in: %w[pending clean rejected] }
  validate :blob_matches_scan_status

  after_create_commit :enqueue_scan
  after_update_commit :enqueue_blob_purge, if: :saved_change_to_blob_id?
  after_destroy_commit :enqueue_destroyed_blob_purge

  def clean?
    scan_status == "clean" && blob_id.present?
  end

  def self.drop_all!(message:)
    message.message_attachments.find_each(&:destroy!)
  end

  private
    def blob_matches_scan_status
      if scan_status == "rejected" && blob_id.present?
        errors.add(:blob, :present)
      elsif scan_status.in?(%w[pending clean]) && blob_id.blank?
        errors.add(:blob, :blank)
      end
    end

    def enqueue_scan
      ScanMessageAttachmentJob.perform_later(id)
    end

    def enqueue_blob_purge
      previous_blob_id = saved_change_to_blob_id.first
      PurgeMessageAttachmentBlobJob.perform_later(previous_blob_id) if previous_blob_id
    end

    def enqueue_destroyed_blob_purge
      PurgeMessageAttachmentBlobJob.perform_later(blob_id) if blob_id
    end
end
