require "test_helper"

class CommunicationModerationControllerTest < ActionDispatch::IntegrationTest
  setup do
    @author = User.create!(email_address: "moderation-author@example.com", password: "password", email_verified_at: Time.current)
    @participant = User.create!(email_address: "moderation-participant@example.com", password: "password", email_verified_at: Time.current)
    @outsider = User.create!(email_address: "moderation-outsider@example.com", password: "password", email_verified_at: Time.current)
    @admin = users(:two)
    @admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Key")
    MfaRecoveryCode.generate_for!(user: @admin)
    PlatformAdminPromotion.call(user: @admin)
    @admin_session = @admin.sessions.create!(mfa_verified_at: Time.current)
    Current.session = @author.sessions.create!
    @conversation = ConversationWorkflow.create!(actor: @author, scope_kind: "direct", subject: "Private", recipient: @participant)
    @message = MessageWorkflow.publish!(actor: @author, conversation: @conversation, body: "Confidential text", idempotency_key: "once")
  end

  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "report is private and a nonparticipant cannot submit a forged report" do
    sign_in_as(@participant)
    post message_reports_path, params: { message_id: @message.id, message_report: { reason: "Private complaint" } }
    assert_redirected_to conversation_path(@conversation)
    report = MessageReport.find_by!(message: @message)
    get admin_message_report_path(report)
    assert_response :not_found
    sign_in_as(@outsider)
    assert_no_difference "MessageReport.count" do
      post message_reports_path, params: { message_id: @message.id, message_report: { reason: "Foreign" } }
    end
    assert_response :not_found
  end

  test "administrator cannot read third party conversations before motivated audited grant" do
    admin_sign_in
    get conversation_path(@conversation)
    assert_response :forbidden
    assert_no_difference "PlatformAdminAccessLog.count" do
      get admin_communication_moderation_events_path
    end
    assert_response :success
    post access_admin_communication_moderation_events_path, params: { access_reason: "Investigate private complaint" }
    assert_redirected_to admin_communication_moderation_events_path
    assert_difference "PlatformAdminAccessLog.count", 1 do
      get conversation_path(@conversation)
    end
    assert_response :success
    assert_includes response.body, "Confidential text"
  end

  test "ordinary accounts and administrators without a motivated grant cannot resolve supplied moderation targets" do
    [ @outsider, @admin ].each do |actor|
      actor == @admin ? admin_sign_in : sign_in_as(actor)
      { "account" => @author.id, "message" => @message.id, "group" => 1 }.each do |type, identifier|
        assert_no_difference [ "CommunicationModerationEvent.count", "PlatformAdminAccessLog.count" ] do
          post admin_communication_moderation_events_path, params: {
            target_type: type, target_id: identifier, moderation_action: "hide_message", reason: "Forged target"
          }
        end
        assert_response :forbidden
      end
    end
    assert_equal "published", @message.reload.status
    assert_not @author.reload.moderation_suspended?
  end

  test "moderation target scopes reject unsupported and protected targets and audit a permitted target before mutation" do
    admin_sign_in
    post access_admin_communication_moderation_events_path, params: { access_reason: "Investigate target" }
    assert_no_difference "CommunicationModerationEvent.count" do
      post admin_communication_moderation_events_path, params: {
        target_type: "session", target_id: @admin_session.id, moderation_action: "suspend_account", reason: "Forged class"
      }
    end
    assert_response :forbidden
    assert_no_difference "CommunicationModerationEvent.count" do
      post admin_communication_moderation_events_path, params: {
        target_type: "account", target_id: @admin.id, moderation_action: "suspend_account", reason: "Protected administrator"
      }
    end
    assert_response :not_found
    assert_difference "CommunicationModerationEvent.count", 1 do
      post admin_communication_moderation_events_path, params: {
        target_type: "message", target_id: @message.id, moderation_action: "hide_message", reason: "Motivated decision"
      }
    end
    assert_response :redirect
    assert_equal "hidden", @message.reload.status
    assert PlatformAdminAccessLog.exists?(actor: @admin, subject_type: "Message", subject_id: @message.id.to_s,
      reason: "Investigate target")
  end

  test "suspension login is restricted to private review and unrelated mutations and conversations are forbidden" do
    seller = users(:one)
    application = SellerApplication.create!(user: seller, status: "accepted")
    seller.update!(seller: true)
    shop = Shop.create!(user: seller, seller_application: application, name: "Unrelated public shop")
    ActsAsTenant.with_tenant(shop) { Product.create!(name: "Public product", published: true) }
    get catalog_shop_path(shop)
    assert_response :success

    Current.session = @admin_session
    event = CommunicationModeration.decide!(actor: @admin, target: @author, action: "suspend_account",
      reason: "Motivated suspension", access_reason: "Investigation")
    Current.reset
    post session_path, params: { email_address: @author.email_address, password: "password" }
    assert_redirected_to moderation_reviews_url
    assert Session.where(user_id: @author.id).sole.restricted?
    get moderation_review_path(event)
    assert_response :success
    post moderation_reviews_path, params: { communication_moderation_event_id: event.id }
    review = ModerationReviewRequest.find_by!(communication_moderation_event: event)
    assert_redirected_to conversation_path(review.conversation)
    get conversation_path(review.conversation)
    assert_response :success
    post conversation_messages_path(review.conversation), params: { message: { body: "Please review", idempotency_key: "request" } }
    assert_redirected_to conversation_path(review.conversation)
    get refresh_conversation_path(review.conversation), as: :json
    assert_response :success
    assert_includes response.parsed_body.fetch("html"), "Please review"
    get refresh_conversation_path(@conversation), as: :json
    assert_response :not_found
    assert_not_includes response.body, "Confidential text"
    get conversation_path(@conversation)
    assert_response :not_found
    patch account_path, params: { user: { service_email_notifications: false } }
    assert_response :forbidden
    get account_path
    assert_response :forbidden
    get catalog_shop_path(shop)
    assert_response :forbidden
    sign_in_as(@outsider)
    get moderation_review_path(event)
    assert_response :not_found
    get conversation_path(review.conversation)
    assert_response :not_found
  end

  test "hidden evidence file rejects an old participant URL and every moderator download has its own audit" do
    Current.session = @author.sessions.first
    file = ActionDispatch::Http::UploadedFile.new(tempfile: StringIO.new("%PDF-1.4\nproof"), filename: "proof.pdf", type: "application/pdf")
    message = MessageWorkflow.publish!(actor: @author, conversation: @conversation, body: "Evidence",
      idempotency_key: "evidence", uploads: [ file ])
    attachment = message.message_attachments.sole
    attachment.update!(scan_status: "clean", scanned_at: Time.current)
    MessageWorkflow.complete_scan!(message_id: message.id)
    Current.session = @admin_session
    CommunicationModeration.decide!(actor: @admin, target: message, action: "hide_message",
      reason: "Preserve evidence", access_reason: "Investigate")
    sign_in_as(@participant)
    get message_attachment_path(attachment)
    assert_response :not_found
    admin_sign_in
    get message_attachment_path(attachment)
    assert_response :forbidden
    post access_admin_communication_moderation_events_path, params: { access_reason: "Inspect held evidence" }
    2.times do
      assert_difference "PlatformAdminAccessLog.where(subject_type: 'MessageAttachment', subject_id: attachment.id.to_s).count", 1 do
        get message_attachment_path(attachment)
      end
      assert_response :success
      assert_equal "%PDF-1.4\nproof", response.body
      assert_includes response.headers["Cache-Control"], "no-store"
    end
  end

  private
    def admin_sign_in
      sign_in_as(@admin)
      Current.session.update!(mfa_verified_at: Time.current)
    end
end
