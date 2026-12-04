module PrivateExportFile
  extend ActiveSupport::Concern

  included do
    attr_accessor :pending_export_blob

    after_rollback :delete_pending_export_blob
    after_commit :clear_pending_export_blob
  end

  private
    def delete_pending_export_blob
      pending_export_blob&.delete
    rescue StandardError => error
      Rails.error.report(error, handled: false, context: { model: self.class.name })
      raise
    end

    def clear_pending_export_blob
      self.pending_export_blob = nil
    end
end
