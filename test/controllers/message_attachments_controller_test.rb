require "test_helper"
require_relative "../support/group_order_test_setup"

class MessageAttachmentsControllerTest < ActionDispatch::IntegrationTest
  include GroupOrderTestSetup

  setup do
    @author, @recipient = users(:one), users(:two)
    @outsider = User.create!(email_address: "outsider-file@example.com", password: "password", email_verified_at: Time.current)
    Current.session = @author.sessions.create!
    @conversation = ConversationWorkflow.create!(actor: @author, scope_kind: "direct", subject: "Files", recipient: @recipient)
    file = ActionDispatch::Http::UploadedFile.new(tempfile: StringIO.new("%PDF-1.4\nsample"), filename: "piece.pdf", type: "application/pdf")
    @message = MessageWorkflow.publish!(actor: @author, conversation: @conversation, body: "Files",
      idempotency_key: "files", uploads: [ file ])
    @attachment = @message.message_attachments.sole
    Current.reset
  end

  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "pending files are inaccessible and clean files download only for participants" do
    sign_in_as(@recipient)
    get message_attachment_path(@attachment)
    assert_response :not_found
    @attachment.update!(scan_status: "clean", scanned_at: Time.current)
    MessageWorkflow.complete_scan!(message_id: @message.id)
    get message_attachment_path(@attachment)
    assert_response :success
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_equal "nosniff", response.headers["X-Content-Type-Options"]
    assert_includes response.headers["Content-Disposition"], "attachment"
    assert_equal "%PDF-1.4\nsample", response.body
    sign_in_as(@outsider)
    get message_attachment_path(@attachment)
    assert_response :not_found
    @message.update!(status: "hidden")
    sign_in_as(@recipient)
    get message_attachment_path(@attachment)
    assert_response :not_found
  end

  test "account closure revokes its access while preserving messages and clean files for the recipient" do
    @attachment.update!(scan_status: "clean", scanned_at: Time.current)
    MessageWorkflow.complete_scan!(message_id: @message.id)
    original_address = @author.email_address
    sign_in_as(@author)
    get message_attachment_path(@attachment)
    assert_response :success

    delete account_path, params: { current_password: "password" }
    assert_redirected_to root_path
    assert @author.reload.account_closed_at?
    assert_empty @author.sessions
    get conversation_path(@conversation)
    assert_redirected_to new_session_path
    get message_attachment_path(@attachment)
    assert_redirected_to new_session_path

    sign_in_as(@recipient)
    get conversation_path(@conversation)
    assert_response :success
    assert_includes response.body, I18n.t("accounts.closed_display_name")
    assert_includes response.body, "Files"
    assert_not_includes response.body, original_address
    assert_select "a[href=?]", message_attachment_path(@attachment)
    get message_attachment_path(@attachment)
    assert_response :success
    assert_equal "%PDF-1.4\nsample", response.body

    sign_in_as(@outsider)
    get conversation_path(@conversation)
    assert_response :not_found
    get message_attachment_path(@attachment)
    assert_response :not_found
  end

  test "recipient closure invalidates old sessions while the author keeps the message and file" do
    @attachment.update!(scan_status: "clean", scanned_at: Time.current)
    MessageWorkflow.complete_scan!(message_id: @message.id)
    sign_in_as(@recipient)
    old_cookie = cookies["session_id"]
    assert old_cookie.present?
    get message_attachment_path(@attachment)
    assert_response :success

    delete account_path, params: { current_password: "password" }
    assert_redirected_to root_path
    assert @recipient.reload.account_closed_at?
    assert_empty @recipient.sessions
    cookies["session_id"] = old_cookie
    get conversation_path(@conversation)
    assert_redirected_to new_session_path
    cookies["session_id"] = old_cookie
    get message_attachment_path(@attachment)
    assert_redirected_to new_session_path

    sign_in_as(@author)
    get conversation_path(@conversation)
    assert_response :success
    assert_includes response.body, "Files"
    assert_select "a[href=?]", message_attachment_path(@attachment)
    get message_attachment_path(@attachment)
    assert_response :success
    assert_equal "%PDF-1.4\nsample", response.body

    sign_in_as(@outsider)
    get conversation_path(@conversation)
    assert_response :not_found
    get message_attachment_path(@attachment)
    assert_response :not_found
  end

  %w[left removed].each do |departure|
    test "group messages and files remain revoked after #{departure} and reentry without affecting other groups or orders" do
      build_group_order_scenario
      order = submit_group_order(@member)
      Current.session = @seller_session
      other_group = GroupWorkflow.create!(actor: @seller, shop: @shop, name: "Other group",
        invitation_email: @member.email_address,
        consent_attributes: { representative_name: "Representative", representative_role: "Director", confirmation_channel: "Email" })
      Current.session = @member_session
      GroupWorkflow.accept_invitation!(actor: @member, token: invitation_token)
      other_conversation = ConversationWorkflow.create!(actor: @member, scope_kind: "group",
        subject: "Other group", shop: @shop, group: other_group)
      other_file = publish_group_file(@member, other_conversation, "Other group file")
      Current.session = @buyer_session
      conversation = ConversationWorkflow.create!(actor: @buyer, scope_kind: "group",
        subject: "Main group", shop: @shop, group: @group)
      old_file = publish_group_file(@buyer, conversation, "Before departure")
      sign_in_as(@member)
      get message_attachment_path(old_file)
      assert_response :success

      ActsAsTenant.with_tenant(@shop) do
        membership = @group.group_memberships.find_by!(user: @member)
        if departure == "left"
          Current.session = @member_session
          GroupWorkflow.leave!(actor: @member, membership:)
        else
          Current.session = @seller_session
          GroupWorkflow.remove_member!(actor: @seller, membership:, reason: "Documented exclusion")
        end
      end
      after_file = publish_group_file(@buyer, conversation, "After departure")
      [ old_file, after_file ].each do |file|
        get message_attachment_path(file)
        assert_response :not_found
      end
      get conversation_path(conversation)
      assert_response :not_found
      get message_attachment_path(other_file)
      assert_response :success
      get order_path(order)
      assert_response :success

      travel 25.hours do
        Current.session = @buyer_session
        GroupWorkflow.invite!(actor: @buyer, group: @group, email: @member.email_address, role: "member")
        Current.session = @member_session
        GroupWorkflow.accept_invitation!(actor: @member, token: invitation_token)
        fresh_file = publish_group_file(@buyer, conversation, "After reentry")
        [ old_file, after_file ].each do |file|
          get message_attachment_path(file)
          assert_response :not_found
        end
        get message_attachment_path(fresh_file)
        assert_response :success
        get conversation_path(conversation)
        assert_response :success
        assert_includes response.body, "After reentry"
        assert_not_includes response.body, "Before departure"
        assert_not_includes response.body, "After departure"
        get message_attachment_path(other_file)
        assert_response :success
        assert_equal "submitted", ActsAsTenant.with_tenant(@shop) { order.reload.status }
      end
    end
  end

  private
    def publish_group_file(actor, conversation, body)
      Current.session = session_for(actor)
      upload = ActionDispatch::Http::UploadedFile.new(tempfile: StringIO.new("%PDF-1.4\nsample"),
        filename: "group.pdf", type: "application/pdf")
      message = MessageWorkflow.publish!(actor:, conversation:, body:, idempotency_key: SecureRandom.uuid, uploads: [ upload ])
      attachment = message.message_attachments.sole
      attachment.update!(scan_status: "clean", scanned_at: Time.current)
      MessageWorkflow.complete_scan!(message_id: message.id)
      attachment
    end
end
