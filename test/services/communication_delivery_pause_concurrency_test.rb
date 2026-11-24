require "test_helper"
require "timeout"

class CommunicationDeliveryPauseConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    suffix = SecureRandom.hex(6)
    @owner = create_user("owner", suffix)
    @owner.update!(seller: true)
    @author = create_user("author", suffix)
    @recipient_user = create_user("recipient", suffix)
    @application = SellerApplication.create!(user: @owner, status: "accepted")
    @shop = Shop.create!(user: @owner, seller_application: @application, name: "Pause concurrency")
    @owner_session = @owner.sessions.create!
    Current.session = @recipient_user.sessions.create!
    preference = NotificationPreferences.update!(actor: @recipient_user, category: "shop_news", channel: "email", enabled: true)
    ActsAsTenant.with_tenant(@shop) do
      @membership = ShopStaffMembership.create!(shop: @shop, user: @author, accepted_at: Time.current)
      @membership.permissions.create!(shop: @shop, permission: "communications", granted_by: @owner, granted_at: Time.current)
      ShopFollow.create!(shop: @shop, user: @recipient_user)
      @communication = Communication.create!(scope_kind: "shop", shop: @shop, author: @author,
        category: "shop_news", target_kind: "shop_followers", subject: "News", body: "Body",
        idempotency_key: SecureRandom.uuid)
      @communication.update!(status: "confirmed", confirmed_at: Time.current, confirmed_revision: @communication.revision,
        confirmed_recipients_digest: "a" * 64)
      @email = @communication.communication_recipients.create!(shop_id: @shop.id, user: @recipient_user,
        channel: "email", confirmed_revision: @communication.revision, confirmed_preference_revision: preference.revision)
      @app = @communication.communication_recipients.create!(shop_id: @shop.id, user: @recipient_user,
        channel: "app", confirmed_revision: @communication.revision)
    end
    Current.reset
  end

  teardown do
    Current.reset
    ActsAsTenant.without_tenant do
      if @shop
        communications = Communication.where(shop_id: @shop.id)
        recipients = CommunicationRecipient.where(communication_id: communications.select(:id))
        CommunicationDeliveryPause.where(shop_id: @shop.id).delete_all
        PersonalNotification.where(communication_recipient_id: recipients.select(:id)).delete_all
        CommunicationRecipientGroup.where(communication_recipient_id: recipients.select(:id)).delete_all
        recipients.delete_all
        communications.delete_all
        ShopFollow.where(shop_id: @shop.id).delete_all
        ShopStaffEvent.where(shop_id: @shop.id).delete_all
        ShopStaffPermission.where(shop_id: @shop.id).delete_all
        ShopStaffMembership.where(shop_id: @shop.id).delete_all
      end
      if @recipient_user
        NotificationPreferenceEvent.where(user_id: @recipient_user.id).delete_all
        NotificationPreference.where(user_id: @recipient_user.id).delete_all
      end
      users = [ @owner, @author, @recipient_user ].compact
      Session.where(user_id: users.map(&:id)).delete_all
      @shop&.delete
      @application&.delete
      users.each(&:delete)
    end
  end

  test "an already engaged delivery finishes before revocation and remaining deliveries stay paused" do
    entered, release, pid = Queue.new, Queue.new, Queue.new
    message = Object.new
    message.define_singleton_method(:deliver_now) do
      entered << true
      Timeout.timeout(10) { release.pop }
    end
    delivery = revocation = nil
    with_test_mailer(message) do
      delivery = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection { CommunicationDeliveryJob.perform_now(@email.id) }
      end
      Timeout.timeout(10) { entered.pop }
      revocation = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          Current.session = Session.find(@owner_session.id)
          pid << ActiveRecord::Base.connection.select_value("SELECT pg_backend_pid()")
          ShopStaffWorkflow.new(actor: User.find(@owner.id), shop: Shop.find(@shop.id))
            .update_permissions!(@membership.id, [])
        ensure
          Current.reset
        end
      end
      backend_pid = Timeout.timeout(10) { pid.pop }
      query = ActiveRecord::Base.sanitize_sql_array([ "SELECT cardinality(pg_blocking_pids(?))", backend_pid ])
      ActiveRecord::Base.uncached do
        Timeout.timeout(10) do
          sleep 0.02 until ActiveRecord::Base.connection.select_value(query).to_i.positive?
        end
      end
      release << true
      Timeout.timeout(30) { delivery.value }
      Timeout.timeout(30) { revocation.value }
    end

    assert_equal "sent", @email.reload.status
    assert_equal "pending", @app.reload.status
    ActsAsTenant.with_tenant(@shop) do
      assert CommunicationDeliveryPause.open.exists?(communication: @communication)
    end
    CommunicationDeliveryJob.perform_now(@app.id)
    assert_equal "pending", @app.reload.status
  ensure
    release << true if release
    [ delivery, revocation ].compact.each { |thread| thread.join(30) }
  end

  test "a delivery waiting for a committed revocation cannot start" do
    backend_pid = Queue.new
    worker = nil
    Current.session = @owner_session
    @shop.with_lock do
      worker = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          backend_pid << ActiveRecord::Base.connection.select_value("SELECT pg_backend_pid()")
          CommunicationDeliveryJob.perform_now(@app.id)
        end
      end
      pid = Timeout.timeout(10) { backend_pid.pop }
      query = ActiveRecord::Base.sanitize_sql_array([ "SELECT cardinality(pg_blocking_pids(?))", pid ])
      ActiveRecord::Base.uncached do
        Timeout.timeout(10) do
          sleep 0.02 until ActiveRecord::Base.connection.select_value(query).to_i.positive?
        end
      end
      ShopStaffWorkflow.new(actor: @owner, shop: @shop).update_permissions!(@membership.id, [])
    end
    Timeout.timeout(30) { worker.value }
    assert_equal "pending", @app.reload.status
    ActsAsTenant.with_tenant(@shop) do
      assert CommunicationDeliveryPause.open.exists?(communication: @communication)
    end
  ensure
    Current.reset
    worker&.join(30)
  end

  test "a resumption waiting for revocation rechecks the author's permission" do
    Current.session = @owner_session
    workflow = ShopStaffWorkflow.new(actor: @owner, shop: @shop)
    workflow.update_permissions!(@membership.id, [])
    pause = ActsAsTenant.with_tenant(@shop) { CommunicationDeliveryPause.open.find_by!(communication: @communication) }
    workflow.update_permissions!(@membership.id, %w[communications])
    backend_pid = Queue.new
    worker = nil
    @owner.with_lock do
      worker = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          Current.session = Session.find(@owner_session.id)
          backend_pid << ActiveRecord::Base.connection.select_value("SELECT pg_backend_pid()")
          CommunicationDeliveryControl.resume!(actor: User.find(@owner.id), pause:)
        rescue Pundit::NotAuthorizedError
          :denied
        ensure
          Current.reset
        end
      end
      pid = Timeout.timeout(10) { backend_pid.pop }
      query = ActiveRecord::Base.sanitize_sql_array([ "SELECT cardinality(pg_blocking_pids(?))", pid ])
      ActiveRecord::Base.uncached do
        Timeout.timeout(10) do
          sleep 0.02 until ActiveRecord::Base.connection.select_value(query).to_i.positive?
        end
      end
      workflow.update_permissions!(@membership.id, [])
    end
    assert_equal :denied, Timeout.timeout(30) { worker.value }
    assert_nil pause.reload.resumed_at
    assert_equal "pending", @app.reload.status
  ensure
    Current.reset
    worker&.join(30)
  end

  test "account closure waits for an engaged email and pauses the remainder" do
    entered, release, pid = Queue.new, Queue.new, Queue.new
    message = Object.new
    message.define_singleton_method(:deliver_now) do
      entered << true
      Timeout.timeout(10) { release.pop }
    end
    delivery = closure = nil
    with_test_mailer(message) do
      delivery = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection { CommunicationDeliveryJob.perform_now(@email.id) }
      end
      Timeout.timeout(10) { entered.pop }
      closure = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          pid << ActiveRecord::Base.connection.select_value("SELECT pg_backend_pid()")
          AccountClosure.call(user: User.find(@author.id), password: "password")
        end
      end
      backend_pid = Timeout.timeout(10) { pid.pop }
      query = ActiveRecord::Base.sanitize_sql_array([ "SELECT cardinality(pg_blocking_pids(?))", backend_pid ])
      ActiveRecord::Base.uncached do
        Timeout.timeout(10) do
          sleep 0.02 until ActiveRecord::Base.connection.select_value(query).to_i.positive?
        end
      end
      release << true
      Timeout.timeout(30) { delivery.value }
      assert_equal :closed, Timeout.timeout(30) { closure.value }
    end

    assert_equal "sent", @email.reload.status
    assert_equal "pending", @app.reload.status
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "account_closed", CommunicationDeliveryPause.open.find_by!(communication: @communication).reason
    end
    CommunicationDeliveryJob.perform_now(@app.id)
    assert_equal "pending", @app.reload.status
  ensure
    release << true if release
    [ delivery, closure ].compact.each { |thread| thread.join(30) }
  end

  private
    def with_test_mailer(message)
      original = CommunicationMailer.method(:notice)
      CommunicationMailer.define_singleton_method(:notice) { |_| message }
      yield
    ensure
      CommunicationMailer.define_singleton_method(:notice, original)
    end

    def create_user(prefix, suffix)
      User.create!(email_address: "pause-#{prefix}-#{suffix}@example.com", password: "password",
        email_verified_at: Time.current)
    end
end
