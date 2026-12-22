require "test_helper"

class AdminSupportRealtimeGrantsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @admin = User.create!(email_address: "admin-grant@example.com", password: "password", email_verified_at: Time.current)
    @admin.update_columns(platform_admin: true)
    @customer = User.create!(email_address: "admin-grant-customer@example.com", password: "password", email_verified_at: Time.current)
    @conversation = Conversation.create!(scope_kind: "support", subject: "Support privé", created_by: @customer)
    @message = @conversation.messages.create!(author: @customer, body: "Contenu privé", idempotency_key: "support",
      published_at: Time.current)
    sign_in_as(@admin)
    @session = Current.session
    @session.update!(mfa_verified_at: Time.current)
  end

  test "grant and refresh require a reason and audit without extending inactivity" do
    post conversation_admin_support_realtime_grant_path(@conversation)
    assert_response :forbidden
    post access_conversations_path, params: { access_reason: "Motif confidentiel" }
    assert_redirected_to conversations_path
    @session.update_columns(last_activity_at: 10.minutes.ago.change(usec: 0))
    activity = @session.reload.last_activity_at
    assert_difference "PlatformAdminAccessLog.count", 1 do
      post conversation_admin_support_realtime_grant_path(@conversation)
      assert_response :no_content
    end
    grant = AdminSupportRealtimeGrant.find_by!(session: @session, conversation: @conversation)
    assert_equal @session.reload.admin_moderation_generation, grant.generation
    assert_operator grant.expires_at, :<=, 10.minutes.from_now
    assert_difference "PlatformAdminAccessLog.count", 1 do
      get refresh_conversation_path(@conversation), as: :json
      assert_response :success
      assert_includes response.parsed_body.fetch("html"), "Contenu privé"
    end
    assert_equal activity, @session.reload.last_activity_at
    assert_equal "no-store", response.headers["Cache-Control"]
  end

  test "renewal invalidates the old generation and revocation prevents HTTP access" do
    post access_conversations_path, params: { access_reason: "Premier motif" }
    post conversation_admin_support_realtime_grant_path(@conversation)
    grant = AdminSupportRealtimeGrant.find_by!(session: @session, conversation: @conversation)
    old_generation = grant.generation
    old_cookie = cookies[Rails.application.config.session_options[:key]]
    post access_conversations_path, params: { access_reason: "Nouveau motif" }
    assert_operator @session.reload.admin_moderation_generation, :>, old_generation
    assert_equal old_generation, grant.reload.generation
    cookies[Rails.application.config.session_options[:key]] = old_cookie
    get refresh_conversation_path(@conversation), as: :json
    assert_response :forbidden
    assert_not_includes response.body, "Contenu privé"

    @admin.update_columns(platform_admin: false)
    get refresh_conversation_path(@conversation), as: :json
    assert_response :not_found
    assert_not_includes response.body, "Contenu privé"
  end

  test "an expired grant can be renewed through the authorized HTTP endpoint" do
    post access_conversations_path, params: { access_reason: "Premier motif" }
    post conversation_admin_support_realtime_grant_path(@conversation)
    assert_response :no_content
    grant = AdminSupportRealtimeGrant.find_by!(session: @session, conversation: @conversation)
    grant.update!(expires_at: 1.second.ago)

    post access_conversations_path, params: { access_reason: "Nouveau motif" }
    post conversation_admin_support_realtime_grant_path(@conversation)
    assert_response :no_content
    assert_equal 1, AdminSupportRealtimeGrant.where(session: @session, conversation: @conversation).count
    assert_equal @session.reload.admin_moderation_generation, grant.reload.generation
    assert_operator grant.expires_at, :>, Time.current
  end

  test "the reason and message body do not enter SQL logs" do
    output = StringIO.new
    previous_logger = ActiveRecord::Base.logger
    ActiveRecord::Base.logger = ActiveSupport::Logger.new(output, level: :debug)
    post access_conversations_path, params: { access_reason: "MOTIF_CONFIDENTIEL_TEST" }
    post conversation_admin_support_realtime_grant_path(@conversation)
    assert_response :no_content
    get refresh_conversation_path(@conversation), as: :json
    assert_response :success
    assert_not_includes output.string, "MOTIF_CONFIDENTIEL_TEST"
    assert_not_includes output.string, "Contenu privé"
  ensure
    ActiveRecord::Base.logger = previous_logger
  end

  test "grant storage failure preserves HTTP access and permits recovery" do
    post access_conversations_path, params: { access_reason: "Consultation" }
    original_lock = AdminSupportRealtimeGrant.method(:lock)
    AdminSupportRealtimeGrant.define_singleton_method(:lock) { raise ActiveRecord::ConnectionNotEstablished }
    begin
      post conversation_admin_support_realtime_grant_path(@conversation)
      assert_response :service_unavailable
      assert_not AdminSupportRealtimeGrant.exists?(session: @session, conversation: @conversation)
    ensure
      AdminSupportRealtimeGrant.define_singleton_method(:lock, original_lock)
    end
    get refresh_conversation_path(@conversation), as: :json
    assert_response :success
    assert_includes response.parsed_body.fetch("html"), "Contenu privé"
    post conversation_admin_support_realtime_grant_path(@conversation)
    assert_response :no_content
  end

  test "support realtime can be disabled while authorized HTTP refresh remains available" do
    post access_conversations_path, params: { access_reason: "Consultation" }
    Rails.configuration.x.admin_support_realtime_enabled = false
    post conversation_admin_support_realtime_grant_path(@conversation)
    assert_response :service_unavailable
    get refresh_conversation_path(@conversation), as: :json
    assert_response :success
    assert_includes response.parsed_body.fetch("html"), "Contenu privé"
  ensure
    Rails.configuration.x.admin_support_realtime_enabled = true
  end
end
