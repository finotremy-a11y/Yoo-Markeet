class SellerExportOutboxRelay
  class Unavailable < StandardError; end

  def self.call!
    raise Unavailable unless Rails.configuration.x.seller_export_async_worker_enabled == true &&
      Rails.configuration.x.seller_export_async_admission_enabled == true &&
      SellerExportRenderJob.queue_adapter.is_a?(ActiveJob::QueueAdapters::SolidQueueAdapter)
    raise Unavailable if ApplicationRecord.connection.transaction_open?

    primary = ApplicationRecord.connection.select_value("SELECT current_database()")
    queue = SolidQueue::Record.connection.select_value("SELECT current_database()")
    raise Unavailable if primary == queue

    ApplicationRecord.uncached { dispatch! }
  end

  def self.dispatch!
    ActsAsTenant.without_tenant do
      ids = SellerExportOutbox.where(dispatch_after: ..Time.current)
        .where.not(seller_export_render_admission_id: SellerExportRenderClaim.select(:seller_export_render_admission_id))
        .order(:id).limit(2).pluck(:id)
      ids.each do |id|
        envelope = ApplicationRecord.transaction do
          outbox = SellerExportOutbox.lock("FOR UPDATE SKIP LOCKED").find_by(id: id, dispatch_after: ..Time.current)
          next unless outbox
          next if SellerExportRenderClaim.exists?(seller_export_render_admission_id: outbox.seller_export_render_admission_id)

          admission = outbox.seller_export_render_admission
          # Only dispatch is deferred; claimed renders/occupied slots never expire or retry.
          outbox.update!(dispatch_after: 1.minute.from_now)
          [ admission.id, admission.fencing_token ]
        end
        next unless envelope

        job = SellerExportRenderJob.perform_later(*envelope)
        raise Unavailable unless job && job.successfully_enqueued?

        SellerExportOutbox.where(id: id).update_all(last_enqueued_at: Time.current)
      end
    end
    private_class_method :dispatch!
  end
end
