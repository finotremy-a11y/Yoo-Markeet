require "test_helper"

class MessageAttachmentUploadTest < ActiveSupport::TestCase
  setup do
    @author = users(:one)
    conversation = Conversation.create!(
      scope_kind: "direct",
      created_by: @author,
      subject: "Échange"
    )
    @message = Message.create!(
      conversation:,
      author: @author,
      body: "Bonjour",
      status: "pending_scan",
      idempotency_key: SecureRandom.uuid
    )
  end

  test "detects PDF bytes instead of trusting the client MIME type" do
    upload = uploaded_file("%PDF-1.4\npreuve", "preuve.pdf", "text/plain")

    attachments = MessageAttachmentUpload.call(message: @message, uploads: [ upload ])

    assert_equal 1, attachments.length
    assert_equal "application/pdf", attachments.first.blob.content_type
    assert_equal "pending", attachments.first.scan_status
  end

  test "rejects an extension that does not match the detected file type" do
    upload = uploaded_file("%PDF-1.4\npreuve", "preuve.png", "image/png")

    assert_raises(MessageAttachmentUpload::InvalidUpload) do
      MessageAttachmentUpload.call(message: @message, uploads: [ upload ])
    end
    assert_empty @message.message_attachments
  end

  test "rejects more than three uploads before processing them" do
    assert_raises(MessageAttachmentUpload::LimitReached) do
      MessageAttachmentUpload.call(message: @message, uploads: [ nil, nil, nil, nil ])
    end
  end

  private
    def uploaded_file(contents, filename, content_type)
      ActionDispatch::Http::UploadedFile.new(
        tempfile: StringIO.new(contents),
        filename:,
        type: content_type
      )
    end
end
