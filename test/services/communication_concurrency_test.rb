require "test_helper"
require "timeout"

class CommunicationConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    assert_equal "PostgreSQL", ActiveRecord::Base.connection.adapter_name
    suffix = SecureRandom.hex(8)
    @seller = User.create!(email_address: "broadcast-seller-#{suffix}@example.com",
      password: "password", email_verified_at: Time.current, seller: true)
    @member = User.create!(email_address: "broadcast-member-#{suffix}@example.com",
      password: "password", email_verified_at: Time.current)
    @application = SellerApplication.create!(user: @seller, status: "accepted")
    @shop = Shop.create!(user: @seller, seller_application: @application, name: "Concurrent broadcasts")
    @seller_session = @seller.sessions.create!
    @member_session = @member.sessions.create!
    ActsAsTenant.current_tenant = @shop
    @group = Group.create!(shop: @shop, name: "Concurrent group")
    @group.group_memberships.create!(shop: @shop, user: @member, role: "primary",
      status: "active", joined_at: Time.current)
    @group.update!(status: "active")
    Current.session = @member_session
    NotificationPreferences.update!(actor: @member, category: "group_announcements", channel: "app", enabled: true)
    Current.session = @seller_session
    @communication = CommunicationWorkflow.create!(actor: @seller, scope_kind: "shop",
      category: "group_announcements", target_kind: "groups", target_ids: [ @group.id ],
      subject: "Concurrent announcement", body: "Read this in the group",
      idempotency_key: SecureRandom.uuid)
    @token = CommunicationWorkflow.preview!(actor: @seller, communication: @communication).fetch(:token)
  end

  teardown do
    Current.reset
    ActsAsTenant.without_tenant do
      user_ids = [ @seller.id, @member.id ]
      communications = Communication.where(shop_id: @shop.id)
      recipients = CommunicationRecipient.where(communication_id: communications.select(:id))
      conversations = Conversation.where(group_id: @group.id)
      messages = Message.where(conversation_id: conversations.select(:id))
      PersonalNotification.where(user_id: user_ids).delete_all
      MessageNotification.where(message_id: messages.select(:id)).delete_all
      messages.delete_all
      ConversationParticipant.where(conversation_id: conversations.select(:id)).delete_all
      conversations.delete_all
      CommunicationRecipientGroup.where(communication_recipient_id: recipients.select(:id)).delete_all
      recipients.delete_all
      CommunicationTarget.where(communication_id: communications.select(:id)).delete_all
      communications.delete_all
      if @staff
        memberships = ShopStaffMembership.where(user_id: @staff.id, shop_id: @shop.id)
        ShopStaffPermission.where(shop_staff_membership_id: memberships.select(:id)).delete_all
        memberships.delete_all
        @staff.sessions.delete_all
        @staff.destroy!
      end
      GroupMembership.where(group_id: @group.id).delete_all
      @group.delete
      @shop.delete
      @application.delete
      NotificationPreferenceEvent.where(user_id: user_ids).delete_all
      NotificationPreference.where(user_id: user_ids).delete_all
      [ @seller, @member ].each(&:destroy!)
    end
    ActsAsTenant.current_tenant = nil
  end

  test "confirmation waiting for the shop lock is denied after communications permission is revoked" do
    @staff = User.create!(email_address: "broadcast-lock-worker@example.com", password: "password",
      email_verified_at: Time.current)
    session = @staff.sessions.create!
    membership = ActsAsTenant.with_tenant(@shop) do
      member = ShopStaffMembership.create!(user: @staff, accepted_at: Time.current)
      member.permissions.create!(permission: "communications", granted_by: @seller, granted_at: Time.current)
      member
    end
    Current.session = session
    draft = CommunicationWorkflow.create!(actor: @staff, scope_kind: "shop", category: "group_announcements",
      target_kind: "groups", target_ids: [ @group.id ], subject: "Annonce", body: "Contenu",
      idempotency_key: "staff-lock")
    token = CommunicationWorkflow.preview!(actor: @staff, communication: draft).fetch(:token)
    worker = nil
    backend_pid = Queue.new
    ActiveRecord::Base.transaction do
      @shop.lock!
      ActsAsTenant.with_tenant(@shop) { membership.permissions.where(permission: "communications").delete_all }
      worker = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          Current.session = Session.find(session.id)
          backend_pid << connection.select_value("SELECT pg_backend_pid()")
          CommunicationWorkflow.confirm!(actor: User.find(@staff.id), communication: Communication.find(draft.id),
            token:, shop_sender_first_name: "Camille")
          :confirmed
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
    assert draft.reload.draft?
    assert_not Conversation.exists?(group_id: @group.id)
    assert_empty draft.communication_recipients
  ensure
    worker&.join(30)
  end

  test "simultaneous confirmations persist one recipient batch and one general group publication" do
    results = race([ @seller_session, @seller_session ]) do
      CommunicationWorkflow.confirm!(actor: User.find(@seller.id),
        communication: Communication.find(@communication.id), token: @token).id
    end

    assert_equal [ @communication.id, @communication.id ], results
    assert @communication.reload.confirmed?
    assert_equal [ [ @member.id, "app" ] ], @communication.communication_recipients.pluck(:user_id, :channel)
    recipient = @communication.communication_recipients.sole
    assert_equal [ @group.id ], recipient.communication_recipient_groups.pluck(:group_id)
    conversation = Conversation.find_by!(group_id: @group.id)
    assert_equal 1, Conversation.where(group_id: @group.id).count
    assert_equal 1, conversation.messages.count
    assert_equal @communication.body, conversation.messages.sole.body
    assert_equal 0, MessageNotification.where(message_id: conversation.messages.select(:id)).count
  end

  test "withdrawal racing queued delivery commits a coherent sent before withdrawal or suppressed outcome" do
    CommunicationWorkflow.confirm!(actor: @seller, communication: @communication, token: @token)
    recipient = @communication.communication_recipients.sole
    confirmed_ids = @communication.communication_recipients.pluck(:id)
    race([ @seller_session, @member_session ]) do |index|
      if index.zero?
        CommunicationDeliveryJob.perform_now(recipient.id)
      else
        NotificationPreferences.update!(actor: User.find(@member.id),
          category: "group_announcements", channel: "app", enabled: false)
      end
    end

    preference = NotificationPreference.find_by!(user: @member, category: "group_announcements", channel: "app")
    withdrawal = NotificationPreferenceEvent.find_by!(notification_preference: preference, enabled: false)
    assert_not preference.enabled?
    assert_equal confirmed_ids, @communication.communication_recipients.pluck(:id)
    recipient.reload
    notices = PersonalNotification.where(user: @member, communication_recipient: recipient)
    assert_includes %w[sent suppressed], recipient.status
    if recipient.status == "sent"
      assert_operator recipient.delivered_at, :<=, withdrawal.occurred_at
      assert_equal 1, notices.count
    else
      assert_nil recipient.delivered_at
      assert_equal "preference_disabled", recipient.suppression_reason
      assert_equal 0, notices.count
    end
    outcome = recipient.attributes.slice("status", "delivered_at", "suppression_reason")
    notice_ids = notices.pluck(:id)
    CommunicationDeliveryJob.perform_now(recipient.id)
    assert_equal outcome, recipient.reload.attributes.slice("status", "delivered_at", "suppression_reason")
    assert_equal notice_ids, notices.pluck(:id)
    assert_equal confirmed_ids, @communication.communication_recipients.pluck(:id)
    conversation = Conversation.find_by!(group_id: @group.id)
    assert_equal 1, conversation.messages.count
    assert_equal 0, MessageNotification.where(message_id: conversation.messages.select(:id)).count
  end

  private
    def race(sessions)
      ready, start = Queue.new, Queue.new
      threads = sessions.each_with_index.map do |session, index|
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            Current.session = Session.find(session.id)
            ActsAsTenant.with_tenant(Shop.find(@shop.id)) do
              ready << true
              Timeout.timeout(10) { start.pop }
              yield index
            end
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
