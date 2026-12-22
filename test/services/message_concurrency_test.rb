require "test_helper"
require "timeout"
require_relative "../support/group_order_test_setup"

class MessageConcurrencyTest < ActiveSupport::TestCase
  include GroupOrderTestSetup
  self.use_transactional_tests = false

  setup do
    build_group_order_scenario
    Current.session = @buyer_session
    @conversation = ConversationWorkflow.create!(actor: @buyer, scope_kind: "group", subject: "Group", shop: @shop, group: @group)
  end

  teardown do
    if @shop_conversation
      MessageNotification.where(message_id: @shop_conversation.messages.select(:id)).delete_all
      @shop_conversation.messages.destroy_all
      @shop_conversation.conversation_participants.delete_all
      @shop_conversation.destroy!
    end
    if @staff
      ActsAsTenant.with_tenant(@shop) do
        ShopStaffPermission.where(shop_staff_membership_id: ShopStaffMembership.where(user_id: @staff.id).select(:id)).delete_all
        ShopStaffMembership.where(user_id: @staff.id).delete_all
      end
      @staff.sessions.delete_all
      @staff.destroy!
    end
    MessageNotification.where(message_id: @conversation.messages.select(:id)).delete_all
    @conversation.messages.destroy_all
    @conversation.destroy!
    destroy_group_order_scenario
  end

  test "a reply waiting on the shop lock is denied after messaging permission is revoked" do
    @staff = User.create!(email_address: "message-lock-worker@example.com", password: "password", email_verified_at: Time.current)
    session = @staff.sessions.create!
    membership = ActsAsTenant.with_tenant(@shop) do
      member = ShopStaffMembership.create!(user: @staff, accepted_at: Time.current)
      member.permissions.create!(permission: "messaging", granted_by: @seller, granted_at: Time.current)
      member
    end
    Current.session = @seller_session
    @shop_conversation = ConversationWorkflow.create!(actor: @seller, scope_kind: "shop", shop: @shop,
      recipient: @buyer, subject: "Boutique")
    worker = nil
    backend_pid = Queue.new
    ActiveRecord::Base.transaction do
      @shop.lock!
      ActsAsTenant.with_tenant(@shop) { membership.permissions.where(permission: "messaging").delete_all }
      worker = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          Current.session = Session.find(session.id)
          backend_pid << connection.select_value("SELECT pg_backend_pid()")
          MessageWorkflow.publish!(actor: User.find(@staff.id), conversation: Conversation.find(@shop_conversation.id),
            body: "Bloqué", idempotency_key: "revoked", shop_sender_first_name: "Camille")
          :published
        rescue Pundit::NotAuthorizedError
          :denied
        ensure
          Current.reset
        end
      end
      pid = Timeout.timeout(10) { backend_pid.pop }
      sql = ActiveRecord::Base.sanitize_sql_array([ "SELECT cardinality(pg_blocking_pids(?))", pid ])
      Timeout.timeout(10) do
        ActiveRecord::Base.uncached do
          sleep 0.02 until ActiveRecord::Base.connection.select_value(sql).to_i.positive?
        end
      end
    end
    assert_equal :denied, Timeout.timeout(30) { worker.value }
    assert_empty @shop_conversation.messages
  ensure
    worker&.join(30)
  end

  test "an attachment download waiting on the account lock is denied after account closure" do
    Current.session = @buyer_session
    @shop_conversation = ConversationWorkflow.create!(actor: @buyer, scope_kind: "direct",
      subject: "Synthetic attachment", recipient: @outsider)
    upload = ActionDispatch::Http::UploadedFile.new(tempfile: StringIO.new("%PDF-1.4\nprivate-synthetic-file"),
      filename: "synthetic.pdf", type: "application/pdf")
    message = MessageWorkflow.publish!(actor: @buyer, conversation: @shop_conversation, body: "Synthetic message",
      idempotency_key: "closure-race", uploads: [ upload ])
    attachment = message.message_attachments.sole
    attachment.update!(scan_status: "clean", scanned_at: Time.current)
    MessageWorkflow.complete_scan!(message_id: message.id)
    client = ActionDispatch::Integration::Session.new(Rails.application)
    client.post("/session", params: { email_address: @outsider.email_address, password: "password" })
    assert_equal 302, client.response.status
    path = "/message_attachments/#{attachment.id}"
    client.get(path)
    assert_equal 200, client.response.status
    assert_equal "%PDF-1.4\nprivate-synthetic-file", client.response.body

    ready = Queue.new
    worker = nil
    User.transaction do
      @outsider.lock!("FOR NO KEY UPDATE")
      connection = ActiveRecord::Base.connection
      blocking_pid = Integer(connection.select_value("SELECT pg_backend_pid()"))
      worker = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |worker_connection|
          ready << Integer(worker_connection.select_value("SELECT pg_backend_pid()"))
          client.get(path)
          [ client.response.status, client.response.body ]
        end
      end
      worker_pid = Timeout.timeout(10) { ready.pop }
      sql = ActiveRecord::Base.sanitize_sql_array([ "SELECT ? = ANY(pg_blocking_pids(?))", blocking_pid, worker_pid ])
      Timeout.timeout(10) do
        connection.uncached { sleep 0.02 until connection.select_value(sql) }
      end
      assert_equal :closed, AccountClosure.call(user: @outsider, password: "password")
    end
    status, body = Timeout.timeout(10) { worker.value }
    assert_equal 403, status
    assert_not_includes body, "private-synthetic-file"
    assert @outsider.reload.account_closed_at?
    assert_empty @outsider.sessions
    assert_equal "published", message.reload.status
    assert attachment.reload.blob.service.exist?(attachment.blob.key)
  ensure
    worker&.join(10)
    worker.kill if worker&.alive?
    worker&.join
  end

  test "a message publication waiting on the account lock is denied after account closure" do
    Current.session = @buyer_session
    @shop_conversation = ConversationWorkflow.create!(actor: @buyer, scope_kind: "direct",
      subject: "Synthetic conversation", recipient: @outsider)
    original = MessageWorkflow.publish!(actor: @buyer, conversation: @shop_conversation,
      body: "Existing synthetic message", idempotency_key: "existing")
    client = ActionDispatch::Integration::Session.new(Rails.application)
    client.post("/session", params: { email_address: @outsider.email_address, password: "password" })
    assert_equal 302, client.response.status
    path = "/conversations/#{@shop_conversation.id}/messages"
    client.post(path, params: { message: { body: "Allowed synthetic reply", idempotency_key: "before-closure" } })
    assert_equal 302, client.response.status
    assert_equal "Allowed synthetic reply", @shop_conversation.messages.order(:id).last.body
    messages = @shop_conversation.messages.order(:id).map(&:attributes)
    notices = MessageNotification.order(:id).map(&:attributes)
    personal_notices = PersonalNotification.order(:id).map(&:attributes)
    deliveries = ActionMailer::Base.deliveries.size

    ready = Queue.new
    worker = nil
    User.transaction do
      @outsider.lock!("FOR NO KEY UPDATE")
      connection = ActiveRecord::Base.connection
      blocking_pid = Integer(connection.select_value("SELECT pg_backend_pid()"))
      worker = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |worker_connection|
          ready << Integer(worker_connection.select_value("SELECT pg_backend_pid()"))
          client.post(path,
            params: { message: { body: "Blocked synthetic reply", idempotency_key: "closure-reply" } })
          client.response.status
        end
      end
      worker_pid = Timeout.timeout(10) { ready.pop }
      sql = ActiveRecord::Base.sanitize_sql_array([ "SELECT ? = ANY(pg_blocking_pids(?))", blocking_pid, worker_pid ])
      Timeout.timeout(10) do
        connection.uncached { sleep 0.02 until connection.select_value(sql) }
      end
      assert_equal :closed, AccountClosure.call(user: @outsider, password: "password")
    end
    assert_equal 403, Timeout.timeout(10) { worker.value }
    assert @outsider.reload.account_closed_at?
    assert_empty @outsider.sessions
    assert_equal messages, @shop_conversation.messages.order(:id).map(&:attributes)
    assert_equal notices, MessageNotification.order(:id).map(&:attributes)
    assert_equal personal_notices, PersonalNotification.order(:id).map(&:attributes)
    assert_equal deliveries, ActionMailer::Base.deliveries.size
    assert_equal "published", original.reload.status
  ensure
    worker&.join(10)
    worker.kill if worker&.alive?
    worker&.join
  end

  test "account closure waiting on publication preserves the committed message for the recipient" do
    @shop_conversation = ConversationWorkflow.create!(actor: @buyer, scope_kind: "direct",
      subject: "Synthetic conversation", recipient: @outsider)
    Current.session = @outsider_session
    ready = Queue.new
    worker = nil
    message = nil

    Message.transaction do
      message = MessageWorkflow.publish!(actor: @outsider, conversation: @shop_conversation,
        body: "Published before closure", idempotency_key: "publication-wins")
      connection = ActiveRecord::Base.connection
      blocking_pid = Integer(connection.select_value("SELECT pg_backend_pid()"))
      worker = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |worker_connection|
          actor = User.find(@outsider.id)
          ready << Integer(worker_connection.select_value("SELECT pg_backend_pid()"))
          AccountClosure.call(user: actor, password: "password")
        ensure
          Current.reset
        end
      end
      worker_pid = Timeout.timeout(10) { ready.pop }
      sql = ActiveRecord::Base.sanitize_sql_array([ "SELECT ? = ANY(pg_blocking_pids(?))", blocking_pid, worker_pid ])
      Timeout.timeout(10) do
        connection.uncached { sleep 0.02 until connection.select_value(sql) }
      end
      assert_not @outsider.reload.account_closed_at?
    end

    assert_equal :closed, Timeout.timeout(10) { worker.value }
    assert @outsider.reload.account_closed_at?
    assert_empty @outsider.sessions
    assert_equal "published", message.reload.status
    assert_equal "Published before closure", message.body
    assert_equal 1, @shop_conversation.messages.where(idempotency_key: "publication-wins").count
    assert_equal [ @buyer.id ], MessageNotification.where(message:).pluck(:recipient_id)
    assert MessagePolicy.new(@buyer, message).show?
    assert_not MessagePolicy.new(@outsider, message).show?
  ensure
    worker&.join(10)
    worker.kill if worker&.alive?
    worker&.join
  end

  test "simultaneous replays publish a single message and notification per recipient" do
    results = race([ @buyer_session, @buyer_session ]) do
      MessageWorkflow.publish!(actor: User.find(@buyer.id), conversation: Conversation.find(@conversation.id),
        body: "Same content", idempotency_key: "same").id
    end
    assert_equal 1, results.uniq.size
    assert_equal 1, @conversation.messages.count
    assert_equal [ @seller.id, @member.id ].sort, MessageNotification.order(:recipient_id).pluck(:recipient_id)
  end

  test "departure racing a publication never retains group access or sends a queued email afterward" do
    race([ @buyer_session, @member_session ]) do |index|
      ActsAsTenant.with_tenant(@shop) do
        if index.zero?
          MessageWorkflow.publish!(actor: User.find(@buyer.id), conversation: Conversation.find(@conversation.id),
            body: "Concurrent", idempotency_key: "concurrent")
        else
          GroupWorkflow.leave!(actor: User.find(@member.id), membership: GroupMembership.find_by!(user_id: @member.id, group_id: @group.id))
        end
      end
    end
    assert_not ConversationPolicy.new(@member, @conversation).show?
    assert_not MessagePolicy.new(@member, @conversation.messages.sole).show?
    assert_no_difference "ActionMailer::Base.deliveries.size" do
      MessageNotification.where(recipient_id: @member.id).each { |notification| MessageNotificationEmailJob.perform_now(notification.id) }
    end
  end

  private
    def race(sessions)
      ready, start = Queue.new, Queue.new
      threads = sessions.each_with_index.map do |session, index|
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            Current.session = Session.find(session.id)
            ready << true
            Timeout.timeout(10) { start.pop }
            yield index
          ensure
            Current.reset
            ActsAsTenant.current_tenant = nil
          end
        end
      end
      sessions.size.times { Timeout.timeout(10) { ready.pop } }
      sessions.size.times { start << true }
      threads.map { |thread| Timeout.timeout(30) { thread.value } }
    ensure
      threads&.each do |thread|
        thread.join(30)
        thread.kill if thread.alive?
        thread.join
      end
    end
end
