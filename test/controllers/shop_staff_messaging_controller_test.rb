require "test_helper"

class ShopStaffMessagingControllerTest < ActionDispatch::IntegrationTest
  setup do
    @owner = User.create!(email_address: "staff-http-owner@example.com", password: "password",
      email_verified_at: Time.current, seller: true)
    @staff = User.create!(email_address: "staff-http-worker@example.com", password: "password", email_verified_at: Time.current)
    @customer = User.create!(email_address: "staff-http-customer@example.com", password: "password", email_verified_at: Time.current)
    application = SellerApplication.create!(user: @owner, status: "accepted")
    @shop = Shop.create!(user: @owner, seller_application: application, name: "Boutique HTTP")
    ActsAsTenant.with_tenant(@shop) do
      @membership = ShopStaffMembership.create!(user: @staff, accepted_at: Time.current)
      %w[messaging communications].each do |permission|
        @membership.permissions.create!(permission:, granted_by: @owner, granted_at: Time.current)
      end
    end
    Current.session = @owner.sessions.create!
    @conversation = ConversationWorkflow.create!(actor: @owner, scope_kind: "shop", shop: @shop,
      recipient: @customer, subject: "Échange HTTP")
    upload = ActionDispatch::Http::UploadedFile.new(tempfile: StringIO.new("%PDF-1.4\nsample"),
      filename: "piece.pdf", type: "application/pdf")
    message = MessageWorkflow.publish!(actor: @owner, conversation: @conversation, body: "Document",
      idempotency_key: "document", uploads: [ upload ])
    @attachment = message.message_attachments.sole
    @attachment.update!(scan_status: "clean", scanned_at: Time.current)
    MessageWorkflow.complete_scan!(message_id: message.id)
    Current.reset
    sign_in_as(@staff)
  end

  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "shop conversation and direct attachment require live messaging permission" do
    get conversation_path(@conversation)
    assert_response :success
    assert_select "input[name='message[shop_sender_first_name]'][required]"
    get message_attachment_path(@attachment)
    assert_response :success
    post conversation_messages_path(@conversation), params: {
      message: { body: "Bonjour", idempotency_key: "staff-http", shop_sender_first_name: "<Camille>" }
    }
    assert_redirected_to conversation_path(@conversation)
    get conversation_path(@conversation)
    assert_includes response.body, "&lt;Camille&gt;"
    assert_not_includes response.body, "<Camille>"
    ActsAsTenant.with_tenant(@shop) { @membership.permissions.find_by!(permission: "messaging").destroy! }
    get conversation_path(@conversation)
    assert_response :not_found
    get message_attachment_path(@attachment)
    assert_response :not_found
    assert_no_difference "Message.count" do
      post conversation_messages_path(@conversation), params: {
        message: { body: "Interdit", idempotency_key: "revoked", shop_sender_first_name: "Camille" }
      }
    end
    assert_response :not_found
  end

  test "refresh only returns currently authorized shop messages without marking notifications read" do
    sign_in_as(@customer)
    notification = PersonalNotification.find_by!(user: @customer, message_notification: MessageNotification.find_by!(
      message: @attachment.message, recipient: @customer))
    assert_nil notification.read_at

    assert_no_difference [ "Message.count", "MessageNotification.count", "PersonalNotification.count" ] do
      get refresh_conversation_path(@conversation), as: :json
      assert_response :success
      result = response.parsed_body
      assert_includes result.fetch("html"), "Document"
      assert_includes result.fetch("html"), message_attachment_path(@attachment)
      assert_equal "no-store", response.headers["Cache-Control"]
      assert result.fetch("latest").present?
      assert result.fetch("version").present?
      get refresh_conversation_path(@conversation), as: :json
      assert_equal result.fetch("version"), response.parsed_body.fetch("version")
    end
    assert_nil notification.reload.read_at
  end

  test "refresh denies another shop and denies old and new messages after staff permission is revoked" do
    get refresh_conversation_path(@conversation), as: :json
    assert_response :success
    assert_includes response.parsed_body.fetch("html"), "Document"

    other_owner = User.create!(email_address: "staff-refresh-other@example.com", password: "password",
      email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: other_owner, status: "accepted")
    other_shop = Shop.create!(user: other_owner, seller_application: application, name: "Autre boutique")
    Current.session = other_owner.sessions.create!
    other_conversation = ConversationWorkflow.create!(actor: other_owner, scope_kind: "shop", shop: other_shop,
      recipient: @customer, subject: "Privé")
    sign_in_as(@staff)
    get refresh_conversation_path(other_conversation), as: :json
    assert_response :not_found

    ActsAsTenant.with_tenant(@shop) { @membership.permissions.find_by!(permission: "messaging").destroy! }
    @conversation.messages.create!(author: @customer, body: "Nouveau message privé", idempotency_key: "after-revocation",
      status: "published", published_at: Time.current)
    get refresh_conversation_path(@conversation), as: :json
    assert_response :not_found
    assert_not_includes response.body, "Document"
    assert_not_includes response.body, "Nouveau message privé"
  end

  test "withdrawing messaging through the staff workflow denies old and new messages and attachments" do
    get refresh_conversation_path(@conversation), as: :json
    assert_response :success
    assert_includes response.parsed_body.fetch("html"), "Document"
    assert_includes response.parsed_body.fetch("html"), message_attachment_path(@attachment)
    get message_attachment_path(@attachment)
    assert_response :success

    Current.set(session: @owner.sessions.create!, shop_context_snapshot: nil) do
      ShopStaffWorkflow.new(actor: @owner, shop: @shop).update_permissions!(@membership.id, %w[communications])
    end
    ActsAsTenant.with_tenant(@shop) do
      assert_equal %w[communications], @membership.reload.permission_keys
      assert @membership.active?
      assert ShopStaffEvent.exists?(shop_staff_membership: @membership, actor: @owner,
        action: "withdrawn", permission: "messaging")
    end

    new_message = Current.set(session: @customer.sessions.create!, shop_context_snapshot: nil) do
      MessageWorkflow.publish!(actor: @customer, conversation: @conversation, body: "Nouveau message privé",
        idempotency_key: "after-workflow-withdrawal")
    end
    assert_equal "published", new_message.reload.status

    get refresh_conversation_path(@conversation), as: :json
    assert_response :not_found
    assert_not_includes response.body, "Document"
    assert_not_includes response.body, "Nouveau message privé"
    assert_not_includes response.body, message_attachment_path(@attachment)
    get conversation_path(@conversation)
    assert_response :not_found
    assert_select "article", count: 0
    assert_select "a[href=?]", message_attachment_path(@attachment), count: 0
    get message_attachment_path(@attachment)
    assert_response :not_found
    assert_no_difference "Message.count" do
      post conversation_messages_path(@conversation), params: {
        message: { body: "Interdit", idempotency_key: "after-workflow-withdrawal-staff", shop_sender_first_name: "Camille" }
      }
    end
    assert_response :not_found

    sign_in_as(@customer)
    get refresh_conversation_path(@conversation), as: :json
    assert_response :success
    assert_includes response.parsed_body.fetch("html"), "Document"
    assert_includes response.parsed_body.fetch("html"), "Nouveau message privé"
    get message_attachment_path(@attachment)
    assert_response :success
  end

  test "refresh keeps pagination links on the conversation" do
    21.times do |index|
      @conversation.messages.create!(author: @customer, body: "Message #{index}", idempotency_key: "page-#{index}",
        status: "published", published_at: Time.current)
    end
    get refresh_conversation_path(@conversation, page: 2), as: :json
    assert_response :success
    assert_equal 2, response.parsed_body.fetch("page")
    assert_includes response.parsed_body.fetch("html"), conversation_path(@conversation)
    assert_not_includes response.parsed_body.fetch("html"), refresh_conversation_path(@conversation)
  end

  test "background refresh does not extend an administrator idle session" do
    admin = User.create!(email_address: "staff-refresh-admin@example.com", password: "password",
      email_verified_at: Time.current)
    admin.update_columns(platform_admin: true)
    sign_in_as(admin)
    admin_session = Current.session
    admin_session.update!(mfa_verified_at: Time.current)
    post access_conversations_path, params: { access_reason: "Consultation" }
    assert_redirected_to conversations_path
    earlier_activity = 10.minutes.ago.change(usec: 0)
    admin_session.update_columns(last_activity_at: earlier_activity)

    get refresh_conversation_path(@conversation), as: :json
    assert_response :success
    assert_equal earlier_activity, admin_session.reload.last_activity_at

    admin_session.update_columns(last_activity_at: 31.minutes.ago)
    get refresh_conversation_path(@conversation), as: :json
    assert_response :unauthorized
    assert_not_includes response.body, "Document"
  end

  test "shop posts use communications permission and the resolved shop" do
    get seller_posts_path
    assert_response :success
    post seller_posts_path, params: { shop_post: { body: "Actualité test", shop_id: 0 } }
    assert_redirected_to seller_posts_path
    assert ActsAsTenant.with_tenant(@shop) { ShopPost.exists?(body: "Actualité test", shop_id: @shop.id) }
    ActsAsTenant.with_tenant(@shop) { @membership.permissions.find_by!(permission: "communications").destroy! }
    get seller_posts_path
    assert_response :not_found
  end

  test "a closed account no longer reveals its frozen signature" do
    post conversation_messages_path(@conversation), params: {
      message: { body: "Bonjour", idempotency_key: "closed-account", shop_sender_first_name: "PrénomSecret" }
    }
    assert_redirected_to conversation_path(@conversation)
    @staff.update_columns(account_closed_at: Time.current)
    sign_in_as(@customer)
    get conversation_path(@conversation)
    assert_response :success
    assert_not_includes response.body, "PrénomSecret"
    assert_includes response.body, I18n.t("accounts.closed_display_name")
  end

  test "canonical group announcement is signed without group access and anonymized on account closure" do
    group = ActsAsTenant.with_tenant(@shop) do
      group = Group.create!(name: "Groupe HTTP")
      group.group_memberships.create!(user: @customer, role: "primary", status: "active", joined_at: Time.current)
      group.update!(status: "active")
      group
    end
    post communications_path, params: { communication: { scope_kind: "shop", category: "group_announcements",
      target_kind: "groups", target_ids: [ group.id ], subject: "Annonce", body: "Contenu",
      idempotency_key: "canonical-http" } }
    communication = Communication.find_by!(idempotency_key: "canonical-http")
    assert_redirected_to edit_communication_path(communication)
    get preview_communication_path(communication)
    assert_response :success
    assert_select "input[name=shop_sender_first_name][required]"
    token = css_select("input[name=token]").sole["value"]
    post confirm_communication_path(communication), params: { token: }
    assert_redirected_to edit_communication_path(communication)
    assert communication.reload.draft?
    post confirm_communication_path(communication), params: { token:, shop_sender_first_name: "PrénomSecret" }
    assert_redirected_to communication_path(communication)
    conversation = Conversation.find_by!(group_id: group.id)
    assert_equal "PrénomSecret", conversation.messages.sole.shop_sender_first_name
    get conversation_path(conversation)
    assert_response :not_found

    sign_in_as(@customer)
    get conversation_path(conversation)
    assert_response :success
    assert_includes response.body, "PrénomSecret"
    @staff.update_columns(account_closed_at: Time.current)
    get conversation_path(conversation)
    assert_response :success
    assert_not_includes response.body, "PrénomSecret"
    assert_includes response.body, I18n.t("accounts.closed_display_name")
  end
end
