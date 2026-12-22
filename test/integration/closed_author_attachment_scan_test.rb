require "test_helper"
require "timeout"

class ClosedAuthorAttachmentScanTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  setup do
    skip "Requires a disposable isolated test database" unless ENV["BILLING_ISOLATED_TEST"] == "1"
    BillingIsolatedSchemaGuard.verify!
    assert_instance_of ActiveJob::QueueAdapters::TestAdapter, ActiveJob::Base.queue_adapter
    assert_equal :test, ActionMailer::Base.delivery_method
    @author = User.create!(email_address: "closed-scan-author-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    @recipient = User.create!(email_address: "closed-scan-recipient-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    Current.session = @author.sessions.create!
    @conversation = ConversationWorkflow.create!(actor: @author, scope_kind: "direct",
      subject: "Synthetic attachment", recipient: @recipient)
  end

  class ConcurrentClosedAuthorAttachmentScanTest < ActionDispatch::IntegrationTest
    include ActiveJob::TestHelper
    self.use_transactional_tests = false

    test "scan waiting on author closure rejects the attachment without publishing or replay effects" do
      skip "Requires a disposable isolated test database" unless ENV["BILLING_ISOLATED_TEST"] == "1"
      BillingIsolatedSchemaGuard.verify!
      assert_instance_of ActiveJob::QueueAdapters::TestAdapter, ActiveJob::Base.queue_adapter
      assert_equal :test, ActionMailer::Base.delivery_method
      author = User.create!(email_address: "scan-race-author-#{SecureRandom.hex(6)}@example.test",
        password: "password", email_verified_at: Time.current)
      recipient = User.create!(email_address: "scan-race-recipient-#{SecureRandom.hex(6)}@example.test",
        password: "password", email_verified_at: Time.current)
      Current.session = author.sessions.create!
      conversation = ConversationWorkflow.create!(actor: author, scope_kind: "direct",
        subject: "Synthetic attachment", recipient: recipient)
      bytes = "%PDF-1.4\nsynthetic-concurrent-scan"
      upload = ActionDispatch::Http::UploadedFile.new(tempfile: StringIO.new(bytes),
        filename: "synthetic.pdf", type: "application/pdf")
      message = MessageWorkflow.publish!(actor: author, conversation: conversation, body: "Synthetic text",
        idempotency_key: SecureRandom.uuid, uploads: [ upload ])
      attachment = message.message_attachments.sole
      blob_id = attachment.blob_id
      recipient_notifications = PersonalNotification.where(user: recipient).count
      delivered = ActionMailer::Base.deliveries.size
      sign_in_as(recipient)
      get message_attachment_path(attachment)
      assert_response :not_found
      assert_not_includes response.body, bytes
      assert_not MessagePolicy.new(recipient, message).show?
      clear_enqueued_jobs

      scan_started = Queue.new
      allow_scan = Queue.new
      worker_info = Queue.new
      scans = 0
      original_scan = ClamAvDocumentScanner.method(:scan)
      ClamAvDocumentScanner.define_singleton_method(:scan) do |_blob|
        scans += 1
        scan_started << true
        Timeout.timeout(10) { allow_scan.pop }
        :clean
      end
      worker = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          worker_info << [ connection.select_value("SELECT pg_backend_pid()").to_i,
                           connection.select_value("SELECT current_user") ]
          ScanMessageAttachmentJob.perform_now(attachment.id)
        end
      ensure
        Current.reset
      end
      worker_pid, worker_role = Timeout.timeout(10) { worker_info.pop }
      Timeout.timeout(10) { scan_started.pop }
      assert_equal "billing_app", worker_role

      User.transaction do
        connection = ActiveRecord::Base.connection
        blocker_pid = connection.select_value("SELECT pg_backend_pid()").to_i
        assert_equal "billing_app", connection.select_value("SELECT current_user")
        assert_not_equal blocker_pid, worker_pid
        assert_equal :closed, AccountClosure.call(user: author, password: "password")
        assert author.reload.account_closed_at?
        allow_scan << true
        sql = ActiveRecord::Base.sanitize_sql_array([ <<~SQL, blocker_pid, worker_pid ])
          SELECT state, wait_event_type, wait_event, query, ? = ANY(pg_blocking_pids(pid)) AS blocked_by_owner
          FROM pg_stat_activity WHERE pid = ?
        SQL
        details = nil
        Timeout.timeout(10) do
          ActiveRecord::Base.uncached do
            loop do
              connection.execute("SELECT pg_stat_clear_snapshot()")
              details = connection.select_one(sql)
              break if details && details["state"] == "active" &&
                details["wait_event_type"] == "Lock" && details["blocked_by_owner"]

              sleep 0.02
            end
          end
        end
        assert_equal "transactionid", details.fetch("wait_event")
        assert_includes details.fetch("query"), '"users"'
        assert_includes details.fetch("query"), "FOR NO KEY UPDATE"
      end
      Timeout.timeout(20) { worker.value }

      assert author.reload.account_closed_at?
      assert_empty author.sessions
      assert_equal "awaiting_text_confirmation", message.reload.status
      assert_nil message.published_at
      assert_equal "rejected", attachment.reload.scan_status
      assert_nil attachment.blob_id
      assert_not MessagePolicy.new(recipient, message).show?
      assert_empty MessageNotification.where(message: message, recipient: recipient)
      assert_equal recipient_notifications, PersonalNotification.where(user: recipient).count
      assert_equal 1, MessageNotification.where(message: message, recipient: author, kind: "attachment_failure").count
      assert_enqueued_with(job: PurgeMessageAttachmentBlobJob, args: [ blob_id ])
      get message_attachment_path(attachment)
      assert_response :not_found
      assert_not_includes response.body, bytes

      notifications = MessageNotification.where(message: message).order(:id).pluck(:id, :recipient_id, :kind)
      jobs = enqueued_jobs.deep_dup
      ScanMessageAttachmentJob.perform_now(attachment.id)
      assert_equal 1, scans
      assert_equal notifications, MessageNotification.where(message: message).order(:id).pluck(:id, :recipient_id, :kind)
      assert_equal jobs, enqueued_jobs
      assert_equal recipient_notifications, PersonalNotification.where(user: recipient).count
      assert_equal "awaiting_text_confirmation", message.reload.status
      assert_nil message.published_at
      assert_equal "rejected", attachment.reload.scan_status
      assert_nil attachment.blob_id
      assert_equal delivered, ActionMailer::Base.deliveries.size
    ensure
      allow_scan << true if defined?(allow_scan) && allow_scan
      worker&.join(20)
      worker&.kill if worker&.alive?
      worker&.join
      ClamAvDocumentScanner.define_singleton_method(:scan, original_scan) if original_scan
      Current.reset
      ActsAsTenant.current_tenant = nil
    end
  end

  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "a clean scan after author closure rejects the attachment and never publishes to the recipient" do
    bytes = "%PDF-1.4\nsynthetic-closed-author"
    upload = ActionDispatch::Http::UploadedFile.new(tempfile: StringIO.new(bytes),
      filename: "synthetic.pdf", type: "application/pdf")
    message = MessageWorkflow.publish!(actor: @author, conversation: @conversation, body: "Synthetic text",
      idempotency_key: SecureRandom.uuid, uploads: [ upload ])
    attachment = message.message_attachments.sole
    blob_id = attachment.blob_id
    delivered = ActionMailer::Base.deliveries.size
    recipient_notifications = PersonalNotification.where(user: @recipient).count
    sign_in_as(@recipient)
    get message_attachment_path(attachment)
    assert_response :not_found
    assert_not_includes response.body, bytes
    assert_not MessagePolicy.new(@recipient, message).show?

    assert_equal :closed, AccountClosure.call(user: @author, password: "password")
    assert @author.reload.account_closed_at?
    assert_empty @author.sessions
    assert_equal "pending_scan", message.reload.status
    assert_equal "pending", attachment.reload.scan_status
    clear_enqueued_jobs

    scans = 0
    original = ClamAvDocumentScanner.method(:scan)
    ClamAvDocumentScanner.define_singleton_method(:scan) do |_blob|
      scans += 1
      :clean
    end
    begin
      assert_enqueued_with(job: PurgeMessageAttachmentBlobJob, args: [ blob_id ]) do
        ScanMessageAttachmentJob.perform_now(attachment.id)
      end
      assert_equal "awaiting_text_confirmation", message.reload.status
      assert_nil message.published_at
      assert_equal "rejected", attachment.reload.scan_status
      assert_nil attachment.blob_id
      assert_not MessagePolicy.new(@recipient, message).show?
      assert_empty MessageNotification.where(message:, recipient: @recipient)
      assert_equal recipient_notifications, PersonalNotification.where(user: @recipient).count
      assert_equal 1, MessageNotification.where(message:, recipient: @author, kind: "attachment_failure").count
      get message_attachment_path(attachment)
      assert_response :not_found
      assert_not_includes response.body, bytes

      assert_no_enqueued_jobs(only: PurgeMessageAttachmentBlobJob) do
        ScanMessageAttachmentJob.perform_now(attachment.id)
      end
      assert_equal 1, scans
      assert_equal "awaiting_text_confirmation", message.reload.status
      assert_nil message.published_at
      assert_equal "rejected", attachment.reload.scan_status
      assert_nil attachment.blob_id
      assert_empty MessageNotification.where(message:, recipient: @recipient)
      assert_equal recipient_notifications, PersonalNotification.where(user: @recipient).count
      assert_equal 1, MessageNotification.where(message:, recipient: @author, kind: "attachment_failure").count
      assert_equal delivered, ActionMailer::Base.deliveries.size
    ensure
      ClamAvDocumentScanner.define_singleton_method(:scan, original)
    end
  end
end
