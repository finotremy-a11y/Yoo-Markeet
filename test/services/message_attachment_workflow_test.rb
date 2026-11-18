require "test_helper"

class MessageAttachmentWorkflowTest < ActiveSupport::TestCase
  setup do
    @author, @recipient = users(:one), users(:two)
    Current.session = @author.sessions.create!
    @conversation = ConversationWorkflow.create!(actor: @author, scope_kind: "direct", subject: "Files", recipient: @recipient)
  end

  teardown { Current.reset }

  test "all pieces must scan clean before publication and a replay cannot publish twice" do
    message = publish([ upload, upload ])
    assert_equal "pending_scan", message.status
    assert_not MessagePolicy.new(@recipient, message).show?
    attachments = message.message_attachments.order(:id).to_a
    scan_as(:clean) do
      ScanMessageAttachmentJob.perform_now(attachments.first.id)
      assert_equal "pending_scan", message.reload.status
      assert_empty MessageNotification.where(message:)
      ScanMessageAttachmentJob.perform_now(attachments.last.id)
      assert_equal "published", message.reload.status
      assert MessagePolicy.new(@recipient, message).show?
      assert_equal 1, MessageNotification.where(message:).count
      ScanMessageAttachmentJob.perform_now(attachments.last.id)
      assert_equal 1, MessageNotification.where(message:).count
    end
  end

  test "malware and scanner failure detach files and never send the text without explicit confirmation" do
    [ :infected, :scanner_unavailable ].each do |result|
      message = publish([ upload ])
      attachment = message.message_attachments.sole
      scan_as(result) { ScanMessageAttachmentJob.perform_now(attachment.id) }
      assert_equal "awaiting_text_confirmation", message.reload.status
      assert_nil attachment.reload.blob_id
      assert_not MessagePolicy.new(@recipient, message).show?
      assert_empty MessageNotification.where(message:, recipient: @recipient)
      failure = MessageNotification.find_by!(message:, recipient: @author, kind: "attachment_failure")
      NotificationPreferences.update!(actor: @author, category: "direct_messages", channel: "email", enabled: false)
      assert_difference "ActionMailer::Base.deliveries.size", 1 do
        MessageNotificationEmailJob.perform_now(failure.id)
        MessageNotificationEmailJob.perform_now(failure.id)
      end
      assert_equal "sent", failure.reload.status
      assert_equal 1, failure.attempts
      scan_as(result) { ScanMessageAttachmentJob.perform_now(attachment.id) }
      assert_equal 1, MessageNotification.where(message:, kind: "attachment_failure").count
      MessageWorkflow.confirm_text_only!(actor: @author, message:)
      assert_equal "published", message.reload.status
      assert_empty message.message_attachments
      assert_equal 1, MessageNotification.where(message:, recipient: @recipient).count
      MessageWorkflow.confirm_text_only!(actor: @author, message:)
      assert_equal 1, MessageNotification.where(message:, recipient: @recipient).count
    end
  end

  test "unrecognized active formats and a fourth file roll back the message and all notifications" do
    [
      [ upload("x.svg", "<svg></svg>", "image/svg+xml") ],
      [ upload("x.zip", "PK\x03\x04archive", "application/zip") ],
      Array.new(4) { upload }
    ].each do |uploads|
      assert_no_difference [ "Message.count", "MessageNotification.count", "ActiveStorage::Blob.count" ] do
        assert_raises(MessageAttachmentUpload::InvalidUpload, MessageAttachmentUpload::LimitReached) { publish(uploads) }
      end
    end
  end

  test "the exact byte limit is accepted and one additional byte is rejected without effects" do
    size = MessageAttachment::MAX_FILE_SIZE
    assert publish([ upload("large.pdf", "%PDF-1.4\n".ljust(size, "x")) ]).persisted?
    assert_no_difference "Message.count" do
      assert_raises(MessageAttachmentUpload::InvalidUpload) { publish([ upload("large.pdf", "%PDF-1.4\n".ljust(size + 1, "x")) ]) }
    end
  end

  test "a clean late scan cannot publish after its sender loses access" do
    message = publish([ upload ])
    @conversation.conversation_participants.find_by!(user: @author).destroy!
    scan_as(:clean) { ScanMessageAttachmentJob.perform_now(message.message_attachments.sole.id) }
    assert_equal "awaiting_text_confirmation", message.reload.status
    assert_empty MessageNotification.where(message:, recipient: @recipient)
    assert_raises(Pundit::NotAuthorizedError) { MessageWorkflow.confirm_text_only!(actor: @author, message:) }
  end

  test "revocation at final publication records a single durable service alert without notifying participants" do
    message = publish([ upload ])
    message.message_attachments.sole.update!(scan_status: "clean", scanned_at: Time.current)
    @conversation.conversation_participants.find_by!(user: @author).destroy!
    2.times { MessageWorkflow.complete_scan!(message_id: message.id) }
    assert_equal "awaiting_text_confirmation", message.reload.status
    assert_empty MessageNotification.where(message:, recipient: @recipient)
    assert_equal 1, MessageNotification.where(message:, recipient: @author, kind: "attachment_failure").count
  end

  private
    def publish(uploads)
      MessageWorkflow.publish!(actor: @author, conversation: @conversation, body: "Private text",
        idempotency_key: SecureRandom.uuid, uploads:)
    end

    def upload(filename = "piece.pdf", bytes = "%PDF-1.4\nsample", type = "application/pdf")
      ActionDispatch::Http::UploadedFile.new(tempfile: StringIO.new(bytes), filename:, type:)
    end

    def scan_as(result)
      original = ClamAvDocumentScanner.method(:scan)
      ClamAvDocumentScanner.define_singleton_method(:scan) { |_blob| result }
      yield
    ensure
      ClamAvDocumentScanner.define_singleton_method(:scan, original)
    end
end
