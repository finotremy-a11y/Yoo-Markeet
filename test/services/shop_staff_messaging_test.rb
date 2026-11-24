require "test_helper"

class ShopStaffMessagingTest < ActiveSupport::TestCase
  setup do
    @owner = User.create!(email_address: "staff-message-owner@example.com", password: "password",
      email_verified_at: Time.current, seller: true)
    @staff = User.create!(email_address: "staff-message-worker@example.com", password: "password", email_verified_at: Time.current)
    @customer = User.create!(email_address: "staff-message-customer@example.com", password: "password", email_verified_at: Time.current)
    application = SellerApplication.create!(user: @owner, status: "accepted")
    @shop = Shop.create!(user: @owner, seller_application: application, name: "Boutique test")
    @owner_session = @owner.sessions.create!
    @staff_session = @staff.sessions.create!
    ActsAsTenant.with_tenant(@shop) do
      @membership = ShopStaffMembership.create!(user: @staff, accepted_at: Time.current)
      %w[messaging communications].each do |permission|
        @membership.permissions.create!(permission:, granted_by: @owner, granted_at: Time.current)
      end
      @group = Group.create!(name: "Groupe test")
      @group.group_memberships.create!(user: @customer, role: "primary", status: "active", joined_at: Time.current)
      @group.update!(status: "active")
    end
    Current.session = @owner_session
    @conversation = ConversationWorkflow.create!(actor: @owner, scope_kind: "shop", shop: @shop,
      recipient: @customer, subject: "Échange boutique")
    Current.session = @staff_session
  end

  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "shop access requires messaging without extending group or unrelated conversations" do
    assert ConversationPolicy.new(@staff, @conversation).show?
    assert ConversationPolicy::Scope.new(@staff, Conversation.all).resolve.exists?(@conversation.id)
    Current.session = @owner_session
    group = ConversationWorkflow.create!(actor: @owner, scope_kind: "group", shop: @shop, group: @group, subject: "Groupe")
    assert_not ConversationPolicy.new(@staff, group).show?
    assert_not ConversationPolicy::Scope.new(@staff, Conversation.all).resolve.exists?(group.id)

    personal = ConversationWorkflow.create!(actor: @owner, scope_kind: "direct", recipient: @staff, subject: "Personnel")
    revoke("messaging")
    assert_not ConversationPolicy.new(@staff, @conversation).show?
    assert ConversationPolicy.new(@staff, personal).show?
  end

  test "messaging and communications independently grant only their own domain" do
    communication = Communication.new(scope_kind: "shop", shop: @shop)
    post = ActsAsTenant.with_tenant(@shop) { ShopPost.new }
    revoke("communications")
    assert ConversationPolicy.new(@staff, @conversation).show?
    assert_not CommunicationPolicy.new(@staff, communication).create?
    assert_not ShopPostPolicy.new(@staff, post).create?

    revoke("messaging")
    assert_not ConversationPolicy.new(@staff, @conversation).show?
    assert_not CommunicationPolicy.new(@staff, communication).create?
    ActsAsTenant.with_tenant(@shop) do
      @membership.permissions.create!(permission: "communications", granted_by: @owner, granted_at: Time.current)
    end
    assert_not ConversationPolicy.new(@staff, @conversation).show?
    assert CommunicationPolicy.new(@staff, communication).create?
    assert ShopPostPolicy.new(@staff, post).create?
  end

  test "staff cannot access another shop or another author's communications, nor platform broadcasts" do
    other_owner = User.create!(email_address: "staff-message-other-owner@example.com", password: "password",
      email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: other_owner, status: "accepted")
    other_shop = Shop.create!(user: other_owner, seller_application: application, name: "Autre boutique")
    Current.session = other_owner.sessions.create!
    other_conversation = ConversationWorkflow.create!(actor: other_owner, scope_kind: "shop", shop: other_shop,
      recipient: @customer, subject: "Autre")
    assert_not ConversationPolicy.new(@staff, other_conversation).show?
    assert_not ConversationPolicy::Scope.new(@staff, Conversation.all).resolve.exists?(other_conversation.id)
    assert_not CommunicationPolicy.new(@staff, Communication.new(scope_kind: "platform")).create?

    Current.session = @owner_session
    own_draft = CommunicationWorkflow.create!(actor: @owner, scope_kind: "shop", category: "group_announcements",
      target_kind: "groups", target_ids: [ @group.id ], subject: "Responsable", body: "Contenu",
      idempotency_key: "owner-draft")
    assert_not CommunicationPolicy.new(@staff, own_draft).show?
    assert_not CommunicationPolicy::Scope.new(@staff, Communication.all).resolve.exists?(own_draft.id)
  end

  test "signature is required, immutable and bound to an idempotent shop message" do
    assert_raises(MessageWorkflow::InvalidAction) { publish(nil) }
    assert_raises(MessageWorkflow::InvalidAction) { publish(" " * 3) }
    assert_raises(MessageWorkflow::InvalidAction) { publish("a" * 81) }
    message = publish("  Camille  ")
    assert_equal "Camille", message.shop_sender_first_name
    assert_equal message.id, publish("Camille").id
    assert_raises(MessageWorkflow::InvalidAction) { publish("Autre") }
    assert_not message.update(shop_sender_first_name: "Autre")
    assert MessagePolicy.new(@customer, message).show?
    revoke("messaging")
    assert_not MessagePolicy.new(@staff, message).show?
    assert_raises(Pundit::NotAuthorizedError) { publish("Camille") }
  end

  test "a shop conversation created by staff keeps the owner and customer as participants" do
    conversation = ConversationWorkflow.create!(actor: @staff, scope_kind: "shop", shop: @shop,
      recipient: @customer, subject: "Nouvel échange")
    assert_equal [ @owner.id, @customer.id ].sort, conversation.conversation_participants.pluck(:user_id).sort
    assert ConversationPolicy.new(@staff, conversation).show?
    revoke("messaging")
    assert_not ConversationPolicy.new(@staff, conversation).show?
    assert ConversationPolicy.new(@owner, conversation).show?
    assert ConversationPolicy.new(@customer, conversation).show?
  end

  test "pending attachments cannot publish after permission is revoked and follow message retention" do
    upload = ActionDispatch::Http::UploadedFile.new(tempfile: StringIO.new("%PDF-1.4\nsample"),
      filename: "piece.pdf", type: "application/pdf")
    message = MessageWorkflow.publish!(actor: @staff, conversation: @conversation, body: "Fichier",
      idempotency_key: "upload", uploads: [ upload ], shop_sender_first_name: "Camille")
    attachment = message.message_attachments.sole
    attachment.update!(scan_status: "clean", scanned_at: Time.current)
    revoke("messaging")
    MessageWorkflow.complete_scan!(message_id: message.id)
    assert_equal "awaiting_text_confirmation", message.reload.status
    assert_raises(Pundit::NotAuthorizedError) do
      MessageWorkflow.confirm_text_only!(actor: @staff, message:)
    end

    deadline = MessageRetention.deadline_for(message)
    MessageRetention.call(at: deadline + 1.second)
    assert_not Message.exists?(message.id)
  end

  test "a queued attachment scan and failure notices recheck messaging permission" do
    upload = ActionDispatch::Http::UploadedFile.new(tempfile: StringIO.new("%PDF-1.4\nsample"),
      filename: "piece.pdf", type: "application/pdf")
    message = MessageWorkflow.publish!(actor: @staff, conversation: @conversation, body: "Fichier",
      idempotency_key: "scan", uploads: [ upload ], shop_sender_first_name: "Camille")
    attachment = message.message_attachments.sole
    revoke("messaging")
    scan_as(:clean) { ScanMessageAttachmentJob.perform_now(attachment.id) }
    assert_equal "awaiting_text_confirmation", message.reload.status
    assert_equal "rejected", attachment.reload.scan_status
    assert_not MessageNotification.exists?(message:)
  end

  test "queued failure notifications no longer expose a signed message after revocation" do
    message = publish("Camille")
    message.update!(status: "awaiting_text_confirmation", published_at: nil)
    notice = MessageNotification.record_attachment_failure!(message)
    personal = PersonalNotification.find_by!(message_notification: notice)
    assert personal.readable_by?(@staff)
    revoke("messaging")
    assert_not personal.readable_by?(@staff)
    assert_not PersonalNotificationPolicy::Scope.new(@staff, PersonalNotification.all).resolve.exists?(personal.id)
    assert_no_difference "ActionMailer::Base.deliveries.size" do
      MessageNotificationEmailJob.perform_now(notice.id)
    end
    assert_equal "suppressed", notice.reload.status
  end

  test "communication permission creates signed canonical group announcements without granting group access" do
    communication = CommunicationWorkflow.create!(actor: @staff, scope_kind: "shop", category: "group_announcements",
      target_kind: "groups", target_ids: [ @group.id ], subject: "Annonce", body: "Bonjour",
      idempotency_key: "staff-announcement")
    preview = CommunicationWorkflow.preview!(actor: @staff, communication:)
    assert_raises(CommunicationWorkflow::InvalidAction) do
      CommunicationWorkflow.confirm!(actor: @staff, communication:, token: preview.fetch(:token))
    end
    assert_no_difference "Message.count" do
      assert_raises(CommunicationWorkflow::InvalidAction) do
        CommunicationWorkflow.confirm!(actor: @staff, communication:, token: preview.fetch(:token), shop_sender_first_name: "a" * 81)
      end
    end
    CommunicationWorkflow.confirm!(actor: @staff, communication:, token: preview.fetch(:token), shop_sender_first_name: "Camille")
    conversation = Conversation.find_by!(group_id: @group.id)
    message = conversation.messages.sole
    assert_equal "published", message.status
    assert_equal "Camille", message.shop_sender_first_name
    assert_not ConversationPolicy.new(@staff, conversation).show?
    assert MessagePolicy.new(@customer, message).show?
    assert_no_difference "Message.count" do
      CommunicationWorkflow.confirm!(actor: @staff, communication:, token: preview.fetch(:token), shop_sender_first_name: "Camille")
    end
    assert_raises(CommunicationWorkflow::StalePreview) do
      CommunicationWorkflow.confirm!(actor: @staff, communication:, token: preview.fetch(:token), shop_sender_first_name: "Autre")
    end
    revoke("communications")
    assert_not CommunicationPolicy.new(@staff, communication.reload).show?
    assert_raises(Pundit::NotAuthorizedError) { CommunicationWorkflow.preview!(actor: @staff, communication:) }
    deadline = MessageRetention.deadline_for(message)
    MessageRetention.call(at: deadline + 1.second)
    assert_not Message.exists?(message.id)
    assert Communication.exists?(communication.id)
  end

  private
    def publish(name)
      MessageWorkflow.publish!(actor: @staff, conversation: @conversation, body: "Bonjour",
        idempotency_key: "same-message", shop_sender_first_name: name)
    end

    def revoke(permission)
      ActsAsTenant.with_tenant(@shop) { @membership.permissions.find_by!(permission:).destroy! }
    end

    def scan_as(result)
      original = ClamAvDocumentScanner.method(:scan)
      ClamAvDocumentScanner.define_singleton_method(:scan) { |_blob| result }
      yield
    ensure
      ClamAvDocumentScanner.define_singleton_method(:scan, original)
    end
end
