require "test_helper"

class ConversationsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @buyer = User.create!(email_address: "messaging-buyer@example.com", password: "password", email_verified_at: Time.current)
    @recipient = User.create!(email_address: "messaging-recipient@example.com", password: "password", email_verified_at: Time.current)
    @outsider = User.create!(email_address: "messaging-outsider@example.com", password: "password", email_verified_at: Time.current)
    Current.session = @buyer.sessions.create!
    @conversation = ConversationWorkflow.create!(actor: @buyer, scope_kind: "direct", subject: "Private subject", recipient: @recipient)
    @message = MessageWorkflow.publish!(actor: @buyer, conversation: @conversation, body: "Private body", idempotency_key: "http")
    Current.reset
  end

  test "participants read their messages while another account cannot enumerate or forge a reply" do
    sign_in_as(@recipient)
    get conversations_path
    assert_response :success
    assert_includes response.body, "Private subject"
    get conversation_path(@conversation)
    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_includes response.body, "Private body"
    source = MessageNotification.find_by!(message: @message, recipient: @recipient)
    assert_nil PersonalNotification.find_by!(message_notification: source).read_at
    sign_in_as(@outsider)
    get conversations_path
    assert_response :success
    assert_not_includes response.body, "Private subject"
    get conversation_path(@conversation)
    assert_response :not_found
    assert_no_difference "Message.count" do
      post conversation_messages_path(@conversation), params: { message: { body: "Forged", idempotency_key: "forged" } }
    end
    assert_response :not_found
  end

  test "a recipient is selected exactly and private content remains escaped" do
    sign_in_as(@buyer)
    post conversations_path, params: { conversation: { scope_kind: "direct", subject: "New", recipient_email: @recipient.email_address } }
    assert_response :redirect
    conversation = Conversation.order(:id).last
    post conversation_messages_path(conversation), params: { message: { body: "<script>alert(1)</script>", idempotency_key: "escape" } }
    assert_redirected_to conversation_path(conversation)
    get conversation_path(conversation)
    assert_select "script", text: "alert(1)", count: 0
    assert_includes response.body, "&lt;script&gt;"
  end

  test "direct refresh checks current access without marking notifications read" do
    source = MessageNotification.find_by!(message: @message, recipient: @recipient)
    notification = PersonalNotification.find_by!(message_notification: source)
    sign_in_as(@recipient)
    get refresh_conversation_path(@conversation), as: :json
    assert_response :success
    assert_includes response.parsed_body.fetch("html"), "Private body"
    assert_nil notification.reload.read_at

    @conversation.conversation_participants.find_by!(user: @recipient).update!(revoked_at: Time.current)
    get refresh_conversation_path(@conversation), as: :json
    assert_response :not_found
    assert_not_includes response.body, "Private body"
    assert_nil notification.reload.read_at
  end

  test "personal refresh reports temporary unavailability when the flag is disabled" do
    previous = Rails.configuration.x.shop_conversation_cable_enabled
    Rails.configuration.x.shop_conversation_cable_enabled = false
    sign_in_as(@recipient)
    get conversation_path(@conversation)
    assert_response :success
    assert_select "[data-controller~='conversation-refresh']", count: 0
    get refresh_conversation_path(@conversation), as: :json
    assert_response :service_unavailable
  ensure
    Rails.configuration.x.shop_conversation_cable_enabled = previous
  end

  test "group refresh excludes messages before the current membership and stops after removal" do
    @buyer.update!(seller: true)
    application = SellerApplication.create!(user: @buyer, status: "accepted")
    shop = Shop.create!(user: @buyer, seller_application: application, name: "Groupe privé")
    group = nil
    membership = nil
    ActsAsTenant.with_tenant(shop) do
      group = Group.create!(name: "Groupe")
      membership = group.group_memberships.create!(user: @recipient, role: "primary", joined_at: 1.day.ago)
      group.update!(status: "active")
    end
    Current.session = @buyer.sessions.create!
    conversation = ConversationWorkflow.create!(actor: @buyer, scope_kind: "group", group:, shop:, subject: "Groupe")
    conversation.messages.create!(author: @buyer, body: "Ancien privé", idempotency_key: "old",
      status: "published", published_at: 2.days.ago)
    conversation.messages.create!(author: @buyer, body: "Nouveau visible", idempotency_key: "new",
      status: "published", published_at: Time.current)
    Current.reset
    sign_in_as(@recipient)
    get refresh_conversation_path(conversation), as: :json
    assert_response :success
    assert_includes response.parsed_body.fetch("html"), "Nouveau visible"
    assert_not_includes response.parsed_body.fetch("html"), "Ancien privé"

    ActsAsTenant.with_tenant(shop) { membership.update!(status: "removed", left_at: Time.current) }
    get refresh_conversation_path(conversation), as: :json
    assert_response :not_found
    assert_not_includes response.body, "Nouveau visible"
  end

  test "conversation index query count is independent of the number of displayed threads" do
    sign_in_as(@recipient)
    get conversations_path
    assert_response :success

    short_list_queries = count_index_queries
    assert_select "article", count: 1

    now = Time.current
    19.times do |index|
      conversation = Conversation.create!(created_by: @buyer, scope_kind: "direct", subject: "Thread #{index}")
      conversation.conversation_participants.create!(user: @recipient, joined_at: now)
    end
    private_thread = Conversation.create!(created_by: @outsider, scope_kind: "direct", subject: "Revoked thread")
    private_thread.conversation_participants.create!(user: @recipient, joined_at: now - 1.day, revoked_at: now)

    full_page_queries = count_index_queries
    assert_select "article", count: 20
    assert_includes response.body, "Private subject"
    assert_not_includes response.body, "Revoked thread"
    assert_equal short_list_queries, full_page_queries
  end

  test "private subjects and bodies are absent from actual SQL and message email instrumentation" do
    sign_in_as(@buyer)
    output = StringIO.new
    previous_logger = ActiveRecord::Base.logger
    ActiveRecord::Base.logger = ActiveSupport::Logger.new(output, level: :debug)
    subject = "PRIVATE_SUBJECT_#{SecureRandom.hex(8)}"
    body = "PRIVATE_BODY_#{SecureRandom.hex(8)}"
    mail_payloads = []
    subscriber = ActiveSupport::Notifications.subscribe("deliver.action_mailer") do |*arguments|
      mail_payloads << arguments.last.inspect
    end
    post conversations_path, params: { conversation: { scope_kind: "direct", subject:, recipient_email: @recipient.email_address } }
    assert_response :redirect
    conversation = Conversation.order(:id).last
    post conversation_messages_path(conversation), params: { message: { body:, idempotency_key: "privacy-marker" } }
    assert_redirected_to conversation_path(conversation)
    notice = MessageNotification.find_by!(message_id: conversation.messages.sole.id)
    MessageNotificationEmailJob.perform_now(notice.id)
    assert_equal "sent", notice.reload.status
    assert_not_empty mail_payloads
    [ subject, body ].each do |marker|
      assert_not_includes output.string, marker
      assert_not_includes mail_payloads.join, marker
      assert_not_includes ActionMailer::Base.deliveries.last.encoded, marker
    end
  ensure
    ActiveRecord::Base.logger = previous_logger
    ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
  end

  private
    def count_index_queries
      count = 0
      counter = lambda do |_name, _start, _finish, _id, payload|
        count += 1 unless payload[:cached] || %w[SCHEMA TRANSACTION].include?(payload[:name])
      end
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get conversations_path }
      assert_response :success
      count
    end
end
