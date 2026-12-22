require "test_helper"
require "timeout"

class ShopStaffConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @owner = User.create!(email_address: "race-owner@example.com", password: "password-long-enough", email_verified_at: Time.current)
    application = SellerApplication.create!(user: @owner, status: "accepted")
    @owner.update!(seller: true)
    @shop = Shop.create!(user: @owner, seller_application: application, name: "Ferme concurrente")
    @manager = User.create!(email_address: "race-manager@example.com", password: "password-long-enough", email_verified_at: Time.current)
    @staff = User.create!(email_address: "race-staff@example.com", password: "password-long-enough", email_verified_at: Time.current)
    ActionMailer::Base.deliveries.clear
  end

  teardown do
    Current.reset
    ActsAsTenant.without_tenant do
      [ ShopStaffEvent, ShopStaffPermission, ShopStaffInvitation, ShopStaffMembership ].each { _1.where(shop_id: @shop.id).delete_all }
    end
    users = [ @owner, @manager, @staff ]
    Session.where(user_id: users.map(&:id)).delete_all
    @shop.delete
    @shop.seller_application.delete
    users.each(&:delete)
  end

  test "acceptance and invitation revocation never both succeed" do
    5.times do |round|
      invitation, token = invite(@owner, "race-#{round}@example.com", %w[catalog])
      recipient = User.create!(email_address: "race-#{round}@example.com", password: "password-long-enough", email_verified_at: Time.current)
      results = race(
        -> { ShopStaffWorkflow.accept!(actor: recipient, token:) && :accepted },
        -> { ShopStaffWorkflow.new(actor: @owner, shop: @shop).revoke_invitation!(invitation.id) && :revoked },
        users: [ recipient, @owner ]
      )

      assert_equal 1, results.count { _1.in?(%i[accepted revoked]) }, results.inspect
      ActsAsTenant.with_tenant(@shop) do
        invitation.reload
        assert_not(invitation.accepted_at && invitation.revoked_at)
        assert_equal (results.include?(:accepted) ? 1 : 0), ShopStaffMembership.active.where(user: recipient).count
      end
    ensure
      ActsAsTenant.without_tenant do
        ShopStaffEvent.where(subject_user: recipient).delete_all
        membership = ShopStaffMembership.find_by(user: recipient)
        ShopStaffPermission.where(shop_staff_membership: membership).delete_all if membership
        membership&.delete
      end
      Session.where(user: recipient).delete_all if recipient
      recipient&.delete
    end
  end

  test "an acceptance racing the revocation of its issuer never grants rights" do
    manager = add_member(@manager, %w[staff catalog])
    _, token = invite(@manager, @staff.email_address, %w[catalog])

    results = race(
      -> { ShopStaffWorkflow.accept!(actor: @staff, token:) && :accepted },
      -> { ShopStaffWorkflow.new(actor: @owner, shop: @shop).revoke!(manager.id) && :revoked },
      users: [ @staff, @owner ]
    )

    assert_includes results, :revoked
    access = ShopAccess.for(user: @staff, shop: @shop)
    # Either the acceptance ran first (then the owner still sees a member to revoke) or it was refused.
    if results.include?(:accepted)
      assert_equal %w[catalog], access.permissions
    else
      assert_nil access
    end
    assert_nil ShopAccess.for(user: @manager, shop: @shop)
  end

  test "an invitation after purge is refused when issuer revocation commits while acceptance waits" do
    manager = add_member(@manager, %w[staff catalog])
    email = "staff-race-#{SecureRandom.hex(6)}@example.test"
    invitation, token = invite(@manager, email, %w[catalog])
    original = User.create!(email_address: email, password: "password-long-enough",
      unverified_account_expires_at: 1.second.ago)
    PurgeUnverifiedAccountsJob.perform_now
    assert_not User.exists?(original.id)
    recipient = User.create!(email_address: email, password: "password-long-enough", email_verified_at: Time.current)
    recipient_session = recipient.sessions.create!
    owner_session = @owner.sessions.create!
    backend_pid = Queue.new
    worker = nil

    ActsAsTenant.with_tenant(@shop) do
      ActiveRecord::Base.transaction do
        User.lock("FOR NO KEY UPDATE").find(@owner.id)
        @shop.lock!
        owner_pid = ActiveRecord::Base.connection.select_value("SELECT pg_backend_pid()")
        Current.session = owner_session
        ShopStaffWorkflow.new(actor: @owner, shop: @shop).revoke!(manager.id)

        worker = Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do |connection|
            Current.session = Session.find(recipient_session.id)
            actor = User.find(recipient.id)
            backend_pid << connection.select_value("SELECT pg_backend_pid()")
            begin
              ShopStaffWorkflow.accept!(actor:, token:)
              :accepted
            rescue ShopStaffWorkflow::InvalidAction
              :denied
            end
          ensure
            Current.reset
          end
        end
        pid = Timeout.timeout(10) { backend_pid.pop }
        sql = ActiveRecord::Base.sanitize_sql_array([ "SELECT ? = ANY(pg_blocking_pids(?))", owner_pid, pid ])
        Timeout.timeout(10) do
          ActiveRecord::Base.uncached do
            sleep 0.02 until ActiveRecord::Base.connection.select_value(sql)
          end
        end
      end

      assert_equal :denied, Timeout.timeout(30) { worker.value }
      assert_equal "revoked", manager.reload.status
      assert_nil invitation.reload.accepted_at
      assert_not ShopStaffMembership.exists?(user: recipient)
      assert_not ShopStaffEvent.where(action: "accepted", subject_user: recipient).exists?
    end
  ensure
    worker&.join(30)
    Current.reset
    Session.where(user: recipient).delete_all if recipient
    recipient&.delete
    original&.delete if original&.persisted?
  end

  test "a rights change waiting on the shop lock is denied after the manager is revoked" do
    manager = add_member(@manager, %w[staff catalog])
    target = add_member(@staff, [])
    manager_session = @manager.sessions.create!
    owner_session = @owner.sessions.create!

    Current.session = manager_session
    ShopStaffWorkflow.new(actor: @manager, shop: @shop).update_permissions!(target.id, %w[catalog])
    ActsAsTenant.with_tenant(@shop) { assert_equal %w[catalog], target.reload.permission_keys }
    ShopStaffWorkflow.new(actor: @manager, shop: @shop).update_permissions!(target.id, [])

    worker = nil
    backend_pid = Queue.new
    expected_target = expected_events = nil
    ActsAsTenant.with_tenant(@shop) do
      ActiveRecord::Base.transaction do
        User.lock("FOR NO KEY UPDATE").find(@owner.id)
        @shop.lock!
        owner_pid = ActiveRecord::Base.connection.select_value("SELECT pg_backend_pid()")
        Current.session = owner_session
        ShopStaffWorkflow.new(actor: @owner, shop: @shop).revoke!(manager.id)
        expected_target = target.reload.attributes
        expected_events = ShopStaffEvent.order(:id).map(&:attributes)

        worker = Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do |connection|
            Current.session = Session.find(manager_session.id)
            actor = User.find(@manager.id)
            shop = Shop.find(@shop.id)
            backend_pid << connection.select_value("SELECT pg_backend_pid()")
            begin
              ShopStaffWorkflow.new(actor:, shop:).update_permissions!(target.id, %w[catalog])
              :changed
            rescue Pundit::NotAuthorizedError
              :denied
            end
          ensure
            Current.reset
          end
        end
        pid = Timeout.timeout(10) { backend_pid.pop }
        sql = ActiveRecord::Base.sanitize_sql_array([ "SELECT ? = ANY(pg_blocking_pids(?))", owner_pid, pid ])
        Timeout.timeout(10) do
          ActiveRecord::Base.uncached do
            sleep 0.02 until ActiveRecord::Base.connection.select_value(sql)
          end
        end
      end
    end

    assert_equal :denied, Timeout.timeout(30) { worker.value }
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "revoked", manager.reload.status
      assert_empty manager.permission_keys
      assert_equal expected_target, target.reload.attributes
      assert_empty target.permission_keys
      assert_equal expected_events, ShopStaffEvent.order(:id).map(&:attributes)
    end
  ensure
    worker&.join(30)
    Current.reset
  end

  private
    def invite(actor, email, permissions)
      Current.session = actor.sessions.create!
      invitation = ShopStaffWorkflow.new(actor:, shop: @shop).invite!(email:, permissions:)
      [ invitation, ActionMailer::Base.deliveries.last.body.to_s[/token=([\w-]+)/, 1] ]
    ensure
      Current.reset
    end

    def add_member(user, permissions)
      _, token = invite(@owner, user.email_address, permissions)
      Current.session = user.sessions.create!
      ShopStaffWorkflow.accept!(actor: user, token:)
    ensure
      Current.reset
    end

    def race(*actions, users:)
      sessions = users.map { _1.sessions.create! }
      ready, start = Queue.new, Queue.new
      threads = actions.each_with_index.map do |action, index|
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            Current.session = Session.find(sessions[index].id)
            ready << true
            Timeout.timeout(10) { start.pop }
            action.call
          rescue ShopStaffWorkflow::InvalidAction, Pundit::NotAuthorizedError => error
            error.class.name
          ensure
            Current.reset
          end
        end
      end
      actions.size.times { Timeout.timeout(10) { ready.pop } }
      actions.size.times { start << true }
      threads.map { |thread| Timeout.timeout(30) { thread.value } }
    ensure
      threads&.each { |thread| thread.join(30) }
    end
end
