require "test_helper"
require_relative "../support/group_order_test_setup"

class MessageRetentionTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper
  include GroupOrderTestSetup

  setup { build_group_order_scenario }
  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "unlinked messages expire individually at exactly 24 months and a hold suspends without restarting" do
    Current.session = @buyer_session
    conversation = ConversationWorkflow.create!(actor: @buyer, scope_kind: "direct", subject: "Private", recipient: @member)
    first = MessageWorkflow.publish!(actor: @buyer, conversation:, body: "First", idempotency_key: "first")
    deadline = first.created_at + 24.months
    newer = travel(1.day) { MessageWorkflow.publish!(actor: @buyer, conversation:, body: "Newer", idempotency_key: "newer") }
    hold = RetentionHold.create!(record_type: "Message", record_id: first.id, placed_by: @seller, placed_at: Time.current, reason: "Dispute")
    assert_equal [ 0, 0 ], MessageRetention.call(at: deadline - Rational(1, 1_000_000))
    assert_equal [ 0, 1 ], MessageRetention.call(at: deadline)
    hold.update!(released_at: deadline)
    assert_equal [ 1, 0 ], MessageRetention.call(at: deadline)
    assert Message.exists?(newer.id)
    assert Conversation.exists?(conversation.id)
    assert_not MessageNotification.exists?(message_id: first.id)
    assert_equal [ 0, 0 ], MessageRetention.call(at: deadline)
  end

  test "support retention starts on explicit closure not creation or inactivity" do
    Current.session = @buyer_session
    conversation = Conversation.create!(scope_kind: "support", created_by: @buyer, subject: "Help")
    [ @buyer, @member ].each { |user| conversation.conversation_participants.create!(user:, joined_at: Time.current) }
    message = MessageWorkflow.publish!(actor: @buyer, conversation:, body: "Help", idempotency_key: "help")
    assert_equal [ 0, 0 ], MessageRetention.call(at: 10.years.from_now)
    ConversationWorkflow.close!(actor: @buyer, conversation:)
    deadline = conversation.closed_at + 12.months
    assert_equal [ 0, 0 ], MessageRetention.call(at: deadline - Rational(1, 1_000_000))
    assert_equal [ 1, 0 ], MessageRetention.call(at: deadline)
    assert_not Message.exists?(message.id)
  end

  test "order-linked messages wait for actual termination and use its date with source holds" do
    order = submit_group_order(@buyer)
    Current.session = @buyer_session
    conversation = ConversationWorkflow.create!(actor: @buyer, scope_kind: "shop", subject: "Order", shop: @shop, order:)
    message = MessageWorkflow.publish!(actor: @buyer, conversation:, body: "Order question", idempotency_key: "question")
    assert_nil MessageRetention.deadline_for(message)
    event = seller_order_action(order, "refuse", reason_code: "other")
    deadline = event.created_at + 24.months
    assert_equal deadline, MessageRetention.deadline_for(message.reload)
    ActsAsTenant.without_tenant do
      assert_equal deadline, MessageRetention.deadline_for(message.reload)
    end
    hold = RetentionHold.create!(record_type: "Order", record_id: order.id, placed_by: @seller, placed_at: Time.current, reason: "Dispute")
    assert_equal [ 0, 1 ], MessageRetention.call(at: deadline)
    hold.update!(released_at: deadline)
    assert_equal [ 1, 0 ], MessageRetention.call(at: deadline)
    assert Order.exists?(order.id)
  end

  test "a message hold preserves its physical file until release and expiry purges only that blob" do
    Current.session = @buyer_session
    conversation = ConversationWorkflow.create!(actor: @buyer, scope_kind: "direct", subject: "File retention", recipient: @member)
    upload = ActionDispatch::Http::UploadedFile.new(tempfile: StringIO.new("%PDF-1.4\nretention"),
      filename: "retention.pdf", type: "application/pdf")
    message = MessageWorkflow.publish!(actor: @buyer, conversation:, body: "File retention",
      idempotency_key: "retention", uploads: [ upload ])
    attachment = message.message_attachments.sole
    blob = attachment.blob
    attachment.update!(scan_status: "clean", scanned_at: Time.current)
    MessageWorkflow.complete_scan!(message_id: message.id)
    deadline = message.created_at + 24.months
    hold = RetentionHold.create!(record_type: "Message", record_id: message.id, placed_by: @seller,
      placed_at: Time.current, reason: "File dispute")
    assert_equal [ 0, 1 ], MessageRetention.call(at: deadline)
    assert blob.service.exist?(blob.key)
    assert MessageAttachment.exists?(attachment.id)
    hold.update!(released_at: deadline)
    perform_enqueued_jobs(only: PurgeMessageAttachmentBlobJob) do
      assert_equal [ 1, 0 ], MessageRetention.call(at: deadline)
    end
    assert_not MessageAttachment.exists?(attachment.id)
    assert_not ActiveStorage::Blob.exists?(blob.id)
    assert_not blob.service.exist?(blob.key)
    assert_not Conversation.exists?(conversation.id)
    assert_equal [ 0, 0 ], MessageRetention.call(at: deadline)
  end

  test "account closure does not restart message and attachment retention" do
    Current.session = @outsider_session
    conversation = ConversationWorkflow.create!(actor: @outsider, scope_kind: "direct", subject: "Retention", recipient: @member)
    upload = ActionDispatch::Http::UploadedFile.new(tempfile: StringIO.new("%PDF-1.4\nretention"),
      filename: "retention.pdf", type: "application/pdf")
    message = MessageWorkflow.publish!(actor: @outsider, conversation:, body: "Retention",
      idempotency_key: "closure-retention", uploads: [ upload ])
    attachment = message.message_attachments.sole
    blob = attachment.blob
    attachment.update!(scan_status: "clean", scanned_at: Time.current)
    MessageWorkflow.complete_scan!(message_id: message.id)
    deadline = message.created_at + 24.months

    travel 2.days do
      assert_equal :closed, AccountClosure.call(user: @outsider, password: "password")
    end
    assert_equal deadline, MessageRetention.deadline_for(message.reload)
    assert_equal [ 0, 0 ], MessageRetention.call(at: deadline - Rational(1, 1_000_000))
    assert Message.exists?(message.id)
    assert blob.service.exist?(blob.key)

    hold = RetentionHold.create!(record_type: "Message", record_id: message.id, placed_by: @seller,
      placed_at: Time.current, reason: "Synthetic dispute")
    assert_equal [ 0, 1 ], MessageRetention.call(at: deadline)
    assert blob.service.exist?(blob.key)
    hold.update!(released_at: deadline)
    perform_enqueued_jobs(only: PurgeMessageAttachmentBlobJob) do
      assert_equal [ 1, 0 ], MessageRetention.call(at: deadline)
    end
    assert_not Message.exists?(message.id)
    assert_not MessageAttachment.exists?(attachment.id)
    assert_not ActiveStorage::Blob.exists?(blob.id)
    assert_not blob.service.exist?(blob.key)
  end
end
