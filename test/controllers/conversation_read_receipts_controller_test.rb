require "test_helper"

class ConversationReadReceiptsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @author = User.create!(email_address: "receipt-author@example.com", password: "password", email_verified_at: Time.current)
    @reader = User.create!(email_address: "receipt-reader@example.com", password: "password", email_verified_at: Time.current)
    @outsider = User.create!(email_address: "receipt-outsider@example.com", password: "password", email_verified_at: Time.current)
    Current.session = @author.sessions.create!
    @conversation = ConversationWorkflow.create!(actor: @author, scope_kind: "direct", recipient: @reader, subject: "Privé")
    @first = MessageWorkflow.publish!(actor: @author, conversation: @conversation, body: "Premier", idempotency_key: "first")
    @second = MessageWorkflow.publish!(actor: @author, conversation: @conversation, body: "Deuxième", idempotency_key: "second")
    @first_notice = PersonalNotification.find_by!(user: @reader,
      message_notification: MessageNotification.find_by!(message: @first, recipient: @reader))
    @second_notice = PersonalNotification.find_by!(user: @reader,
      message_notification: MessageNotification.find_by!(message: @second, recipient: @reader))
    Current.reset
    sign_in_as(@reader)
  end

  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "only an acknowledged message is marked and retries are idempotent" do
    get conversation_path(@conversation)
    assert_response :success
    get refresh_conversation_path(@conversation), as: :json
    assert_response :success
    assert_nil @first_notice.reload.read_at
    assert_nil @second_notice.reload.read_at

    post conversation_read_receipt_path(@conversation), params: { message_ids: [ @first.id.to_s ] }, as: :json
    assert_response :no_content
    read_at = @first_notice.reload.read_at
    assert read_at
    assert_nil @second_notice.reload.read_at
    post conversation_read_receipt_path(@conversation), params: { message_ids: [ @first.id.to_s ] }, as: :json
    assert_response :no_content
    assert_equal read_at, @first_notice.reload.read_at
  end

  test "refresh versions change when an application notification appears or is acknowledged" do
    message = @conversation.messages.create!(author: @author, body: "Retardé", idempotency_key: "delayed",
      status: "published", published_at: Time.current)
    get refresh_conversation_path(@conversation), as: :json
    before_delivery = response.parsed_body.fetch("version")
    MessageNotification.record!(message)
    get refresh_conversation_path(@conversation), as: :json
    after_delivery = response.parsed_body.fetch("version")
    assert_not_equal before_delivery, after_delivery
    assert_includes response.parsed_body.fetch("html"), %(data-message-visibility-id="#{message.id}")

    post conversation_read_receipt_path(@conversation), params: { message_ids: [ message.id.to_s ] }, as: :json
    assert_response :no_content
    get refresh_conversation_path(@conversation), as: :json
    assert_not_equal after_delivery, response.parsed_body.fetch("version")
  end

  test "forged or revoked access cannot change any notification" do
    @second.update!(status: "hidden")
    post conversation_read_receipt_path(@conversation), params: { message_ids: [ @first.id.to_s, @second.id.to_s ] }, as: :json
    assert_response :conflict
    assert_nil @first_notice.reload.read_at
    assert_nil @second_notice.reload.read_at

    @conversation.conversation_participants.find_by!(user: @reader).update!(revoked_at: Time.current)
    post conversation_read_receipt_path(@conversation), params: { message_ids: [ @first.id.to_s ] }, as: :json
    assert_response :not_found
    assert_nil @first_notice.reload.read_at
    sign_in_as(@outsider)
    post conversation_read_receipt_path(@conversation), params: { message_ids: [ @first.id.to_s ] }, as: :json
    assert_response :not_found
    assert_nil @first_notice.reload.read_at
  end

  test "a deleted session and invalid identifiers never mark a notification" do
    post conversation_read_receipt_path(@conversation), params: { message_ids: [ "invalid" ] }, as: :json
    assert_response :bad_request
    post conversation_read_receipt_path(@conversation), params: { message_ids: Array.new(21, @first.id.to_s) }, as: :json
    assert_response :bad_request
    assert_nil @first_notice.reload.read_at
    Current.session.destroy!
    Current.reset
    post conversation_read_receipt_path(@conversation), params: { message_ids: [ @first.id.to_s ] }, as: :json
    assert_response :unauthorized
    assert_nil @first_notice.reload.read_at
  end

  test "a message from another conversation cannot be mixed into a receipt" do
    Current.session = @author.sessions.first
    other = ConversationWorkflow.create!(actor: @author, scope_kind: "direct", recipient: @reader, subject: "Autre")
    other_message = MessageWorkflow.publish!(actor: @author, conversation: other, body: "Autre", idempotency_key: "other")
    other_notice = PersonalNotification.find_by!(user: @reader,
      message_notification: MessageNotification.find_by!(message: other_message, recipient: @reader))
    sign_in_as(@reader)
    post conversation_read_receipt_path(@conversation),
      params: { message_ids: [ @first.id.to_s, other_message.id.to_s ] }, as: :json
    assert_response :conflict
    assert_nil @first_notice.reload.read_at
    assert_nil other_notice.reload.read_at
  end

  test "a group message from a previous membership period cannot be acknowledged" do
    @author.update!(seller: true)
    application = SellerApplication.create!(user: @author, status: "accepted")
    shop = Shop.create!(user: @author, seller_application: application, name: "Boutique")
    group = nil
    membership = nil
    ActsAsTenant.with_tenant(shop) do
      group = Group.create!(name: "Groupe")
      membership = group.group_memberships.create!(user: @reader, role: "primary", joined_at: 3.days.ago)
      group.update!(status: "active")
    end
    Current.session = @author.sessions.create!
    conversation = ConversationWorkflow.create!(actor: @author, scope_kind: "group", shop:, group:, subject: "Groupe")
    message = conversation.messages.create!(author: @author, body: "Ancien", idempotency_key: "old",
      status: "published", published_at: 2.days.ago)
    Current.session = @reader.sessions.create!
    NotificationPreferences.update!(actor: @reader, category: "group_announcements", channel: "app", enabled: true)
    MessageNotification.record!(message)
    notice = PersonalNotification.find_by!(user: @reader, message_notification: MessageNotification.find_by!(message:, recipient: @reader))
    ActsAsTenant.with_tenant(shop) { membership.update!(joined_at: 1.day.ago) }
    sign_in_as(@reader)
    post conversation_read_receipt_path(conversation), params: { message_ids: [ message.id.to_s ] }, as: :json
    assert_response :conflict
    assert_nil notice.reload.read_at
  end

  test "legacy mode keeps the existing visit behavior and closes acknowledgments" do
    previous = Rails.configuration.x.message_visibility_read_mode
    Rails.configuration.x.message_visibility_read_mode = "legacy"
    post conversation_read_receipt_path(@conversation), params: { message_ids: [ @first.id.to_s ] }, as: :json
    assert_response :service_unavailable
    assert_nil @first_notice.reload.read_at
    get conversation_path(@conversation)
    assert_response :success
    assert @first_notice.reload.read_at
  ensure
    Rails.configuration.x.message_visibility_read_mode = previous
  end

  test "paused acknowledgments preserve unread notifications on refresh and reopening" do
    previous = Rails.configuration.x.message_visibility_read_mode
    get conversation_path(@conversation)
    assert_response :success
    assert_nil @first_notice.reload.read_at
    Rails.configuration.x.message_visibility_read_mode = "paused"
    post conversation_read_receipt_path(@conversation), params: { message_ids: [ @first.id.to_s ] }, as: :json
    assert_response :service_unavailable
    get refresh_conversation_path(@conversation), as: :json
    assert_response :success
    get conversation_path(@conversation)
    assert_response :success
    assert_select "[data-controller~='message-visibility']", count: 0
    assert_includes response.body, I18n.t("messaging.visibility.paused")
    assert_nil @first_notice.reload.read_at
    assert_nil @second_notice.reload.read_at
  ensure
    Rails.configuration.x.message_visibility_read_mode = previous
  end

  test "administrator receipts retain motivated audit and do not extend the idle session" do
    admin = User.create!(email_address: "receipt-admin@example.com", password: "password", email_verified_at: Time.current)
    admin.update_columns(platform_admin: true)
    Current.session = @author.sessions.first
    conversation = ConversationWorkflow.create!(actor: @author, scope_kind: "support", recipient: admin, subject: "Support")
    message = MessageWorkflow.publish!(actor: @author, conversation:, body: "Support", idempotency_key: "admin")
    second = MessageWorkflow.publish!(actor: @author, conversation:, body: "Encore", idempotency_key: "admin-second")
    notice = PersonalNotification.find_by!(user: admin, message_notification: MessageNotification.find_by!(message:, recipient: admin))
    second_notice = PersonalNotification.find_by!(user: admin,
      message_notification: MessageNotification.find_by!(message: second, recipient: admin))
    sign_in_as(admin)
    admin_session = Current.session
    admin_session.update!(mfa_verified_at: Time.current)
    assert_no_difference "PlatformAdminAccessLog.count" do
      post conversation_read_receipt_path(conversation), params: { message_ids: [ message.id.to_s ] }, as: :json
    end
    assert_response :forbidden
    assert_nil notice.reload.read_at
    post access_conversations_path, params: { access_reason: "Consultation" }
    assert_response :redirect
    idle_at = 10.minutes.ago.change(usec: 0)
    admin_session.update_columns(last_activity_at: idle_at)

    assert_difference "PlatformAdminAccessLog.count", 1 do
      post conversation_read_receipt_path(conversation), params: { message_ids: [ message.id.to_s ] }, as: :json
    end
    assert_response :no_content
    assert notice.reload.read_at
    assert_equal idle_at, admin_session.reload.last_activity_at
    admin_session.update_columns(mfa_verified_at: nil)
    post conversation_read_receipt_path(conversation), params: { message_ids: [ second.id.to_s ] }, as: :json
    assert_response :unauthorized
    assert_nil second_notice.reload.read_at
  end

  test "a restricted session may acknowledge only its authorized support review" do
    @outsider.update_columns(platform_admin: true)
    admin_session = @outsider.sessions.create!(mfa_verified_at: Time.current)
    Current.session = admin_session
    event = CommunicationModeration.decide!(actor: @outsider, target: @reader, action: "suspend_account",
      reason: "Suspension", access_reason: "Consultation")
    Current.session = @reader.sessions.create!(restricted: true)
    review = CommunicationModeration.review!(actor: @reader, event:)
    Current.session = admin_session
    message = MessageWorkflow.publish!(actor: @outsider, conversation: review.conversation,
      body: "Réponse", idempotency_key: "review", access_reason: "Consultation")
    notice = PersonalNotification.find_by!(user: @reader,
      message_notification: MessageNotification.find_by!(message:, recipient: @reader))
    sign_in_as(@reader)
    Current.session.update!(restricted: true)
    post conversation_read_receipt_path(review.conversation), params: { message_ids: [ message.id.to_s ] }, as: :json
    assert_response :no_content
    assert notice.reload.read_at
    post conversation_read_receipt_path(@conversation), params: { message_ids: [ @first.id.to_s ] }, as: :json
    assert_response :not_found
    assert_nil @first_notice.reload.read_at
  end
end
