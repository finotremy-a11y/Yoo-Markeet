class PrivateExportCleanupJob < ApplicationJob
  queue_as :default

  BATCH_SIZE = 500
  LOCK_IDS = { "orders" => 7_140_001, "professional_customers" => 7_140_002 }.freeze

  class UnsafeBlobError < StandardError; end
  class DisabledError < StandardError; end
  class PartialFailure < StandardError; end

  def self.ensure_cleanup_enabled!
    return if Rails.configuration.x.private_export_cleanup_enabled == true

    raise DisabledError, "Private export cleanup must be explicitly enabled"
  end

  def self.discard_after_restore!
    ensure_cleanup_enabled!
    ensure_restore_disabled!
    new.send(:cleanup, restore: true)
  end

  def self.ensure_restore_disabled!
    raise NotImplementedError
  end

  def perform(at: Time.current)
    cleanup(at: at)
  end

  private
    def export_model
      raise NotImplementedError
    end

    def domain
      raise NotImplementedError
    end

    def cleanup(at: nil, restore: false)
      self.class.ensure_cleanup_enabled!
      raise "Export cleanup cannot run inside a transaction" if export_model.connection.transaction_open?

      ApplicationRecord.connection_pool.with_connection do |connection|
        lock_id = LOCK_IDS.fetch(domain)
        acquired = connection.uncached { connection.select_value("SELECT pg_try_advisory_lock(#{lock_id})") }
        unless acquired
          ActiveSupport::Notifications.instrument("private_export_cleanup.busy", domain: domain)
          return
        end

        begin
          ActsAsTenant.without_tenant do
            if restore
              export_model.find_each do |export|
                self.class.ensure_restore_disabled!
                cleanup_export(export.id, at: at, restore: true)
              end
            else
              cleanup_batch(at)
            end
          end
        ensure
          released = connection.uncached { connection.select_value("SELECT pg_advisory_unlock(#{lock_id})") }
          raise "Export cleanup lock lost" unless released
        end
      end
    rescue StandardError => error
      Rails.error.report(error, handled: false, context: { job: self.class.name, restore: restore })
      raise
    end

    def cleanup_batch(at)
      state = PrivateExportCleanupState.find_or_create_by!(domain: domain) { it.monitoring_started_at = at }
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      state.update!(last_started_at: at, retry_runs: state.retry_runs + (state.failed_count.positive? ? 1 : 0))
      due = export_model.expired_or_invalidated(at)
      ids = due.where("id > ?", state.cursor_id).order(:id).limit(BATCH_SIZE).pluck(:id)
      if ids.size < BATCH_SIZE
        ids.concat(due.where("id <= ?", state.cursor_id).order(:id).limit(BATCH_SIZE - ids.size).pluck(:id))
      end
      deleted = 0
      failed = 0
      ids.each do |id|
        self.class.ensure_cleanup_enabled!
        begin
          deleted += 1 if cleanup_export(id, at: at, restore: false)
        rescue StandardError => error
          failed += 1
          # Export IDs and storage keys are not needed in the operational alert stream.
          Rails.error.report(error, handled: true, context: { job: self.class.name, export_domain: domain })
        end
      end
      now = Time.current
      state.update!(last_finished_at: now, last_success_at: failed.zero? ? now : state.last_success_at,
        cursor_id: ids.last || 0, deleted_count: deleted, failed_count: failed,
        pending_count: due.count, oldest_due_at: due.minimum("LEAST(expires_at, COALESCE(invalidated_at, expires_at))"),
        duration_ms: ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1_000).round)
      ActiveSupport::Notifications.instrument("private_export_cleanup.completed",
        domain: domain, deleted: deleted, failed: failed, pending: state.pending_count, duration_ms: state.duration_ms)
      state.alerts(at: now).each do |code|
        Rails.error.report(PrivateExportCleanupMonitorJob::Alert.new("Export cleanup alert: #{code}"),
          handled: true, context: { export_domain: domain, alert_code: code })
      end
      raise PartialFailure, "Export cleanup batch failed for #{failed} files" if failed.positive?

      state
    end

    def cleanup_export(id, at:, restore:)
      self.class.ensure_cleanup_enabled!
      self.class.ensure_restore_disabled! if restore
      export_model.transaction do
        export = export_model.lock.find_by(id: id)
        next false unless export
        next false unless restore || export.invalidated_at.present? || export.expires_at <= at

        attachments = ActiveStorage::Attachment.where(record: export, name: "file").lock.to_a
        attachments.each { |attachment| delete_file!(attachment) }
        export.destroy!
        true
      end
    end

    def delete_file!(attachment)
      blob = ActiveStorage::Blob.lock.find(attachment.blob_id)
      if blob.attachments.where.not(id: attachment.id).exists? ||
          blob.variant_records.exists? || blob.preview_image_attachment.present?
        raise UnsafeBlobError, "Export blob is shared or has derivatives"
      end

      # Delete storage first: rollback keeps the key available for an idempotent retry.
      blob.delete
      attachment.delete
      blob.destroy!
    end
end
