require "test_helper"
require "timeout"

class ShopSelectionConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @user = User.create!(email_address: "selection-race@example.com", password: "password",
      email_verified_at: Time.current, seller: true)
    @application = SellerApplication.create!(user: @user, status: "accepted")
    @shop = Shop.create!(user: @user, seller_application: @application, name: "Sélection concurrente")
    @session = @user.sessions.create!
  end

  teardown do
    Current.reset
    if @staff
      ActsAsTenant.with_tenant(@shop) do
        ShopStaffEvent.where(shop_id: @shop.id).delete_all
        ShopStaffPermission.where(shop_id: @shop.id).delete_all
        ShopStaffMembership.where(shop_id: @shop.id).delete_all
      end
      @staff.reload.destroy!
    end
    @session.destroy!
    @shop.delete
    @application.destroy!
    @user.destroy!
  end

  test "a concurrent selection is refused while the session context is in use" do
    worker = nil
    ShopSelection.with_context_lock(@session.id) do
      worker = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ShopSelection.select!(user: @user, session: @session, shop_id: @shop.id, version: 0)
          :selected
        rescue ShopSelection::Busy
          :busy
        end
      end
      assert worker.join(5), "the concurrent selection must not wait for the lock"
      assert_equal :busy, worker.value
    end
    ShopSelection.select!(user: @user, session: @session, shop_id: @shop.id, version: 0)
    assert_equal @shop.id, @session.reload.selected_shop_id
  ensure
    worker&.join(5)
  end

  test "a transaction refuses an obsolete context after its advisory lock is lost" do
    @session.update!(selected_shop_id: @shop.id, shop_context_version: 1)
    snapshot = [ @session.id, @shop.id, 1 ].freeze
    error = assert_raises(ShopSelection::LockLost) do
      ShopSelection.with_context_lock(@session.id) do
        Current.set(session: @session, shop_context_snapshot: snapshot) do
          connection = ActiveRecord::Base.connection
          pid = connection.select_value("SELECT pg_backend_pid()")
          worker = Thread.new do
            ActiveRecord::Base.connection_pool.with_connection do |other|
              other.select_value("SELECT pg_terminate_backend(#{Integer(pid)})")
              user = User.find(@user.id)
              session = Session.find(@session.id)
              ShopSelection.select!(user:, session:, shop_id: @shop.id, version: 1)
            end
          end
          assert worker.join(10), "the new selection must finish after the connection is lost"
          worker.value
          connection.query("SELECT 1")
          User.transaction do
            ShopSelection.lock_current_context!(user: @user)
            @shop.update!(name: "Ancien contexte")
          end
        end
      end
    end
    assert_instance_of ShopSelection::StaleContext, error.cause
    assert_equal 2, @session.reload.shop_context_version
    assert_equal "Sélection concurrente", @shop.reload.name
  end

  test "an action waiting on the actor is refused after concurrent account closure" do
    @staff = User.create!(email_address: "selection-closing@example.com", password: "password",
      email_verified_at: Time.current)
    ActsAsTenant.with_tenant(@shop) do
      membership = ShopStaffMembership.create!(user: @staff, accepted_at: Time.current)
      membership.permissions.create!(permission: "catalog", granted_by: @user, granted_at: Time.current)
    end
    session = @staff.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 1)
    snapshot = [ session.id, @shop.id, 1 ]
    ready = Queue.new
    worker = nil
    User.transaction do
      @staff.lock!("FOR NO KEY UPDATE")
      worker = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          actor = User.find(@staff.id)
          Current.set(session: Session.find(session.id), shop_context_snapshot: snapshot) do
            ready << connection.select_value("SELECT pg_backend_pid()")
            User.transaction { ShopSelection.lock_current_context!(user: actor) }
          end
          :allowed
        rescue Pundit::NotAuthorizedError
          :denied
        end
      end
      pid = Timeout.timeout(10) { ready.pop }
      Timeout.timeout(10) do
        loop do
          connection = ActiveRecord::Base.connection
          waiting = connection.uncached do
            connection.select_value("SELECT wait_event_type = 'Lock' FROM pg_stat_activity WHERE pid = #{Integer(pid)}")
          end
          break if waiting
          sleep 0.02
        end
      end
      assert_equal :closed, AccountClosure.call(user: @staff, password: "password")
    end
    assert worker.join(10), "the waiting action must finish after account closure"
    assert_equal :denied, worker.value
    assert_nil Session.find_by(id: session.id)
  ensure
    worker&.join(10)
  end

  test "a seller read cannot overlap a switch of the same session" do
    client = ActionDispatch::Integration::Session.new(Rails.application)
    client.post("/session", params: { email_address: @user.email_address, password: "password" })
    assert_equal 302, client.response.status
    client.get("/seller/products")
    assert_equal 200, client.response.status
    browser_session = @user.sessions.where.not(id: @session.id).sole
    worker = nil
    ShopSelection.with_context_lock(browser_session.id) do
      worker = Thread.new do
        client.get("/seller/products")
        client.response.status
      end
      assert worker.join(10), "the concurrent read must not wait for the lock"
      assert_equal 409, worker.value
    end
    client.get("/seller/products")
    assert_equal 200, client.response.status
  ensure
    worker&.join(10)
  end

  test "the seller dashboard refuses a read while the session context is in use" do
    client = ActionDispatch::Integration::Session.new(Rails.application)
    client.post("/session", params: { email_address: @user.email_address, password: "password" })
    client.get("/seller")
    assert_equal 200, client.response.status
    browser_session = @user.sessions.where.not(id: @session.id).sole
    worker = nil
    ShopSelection.with_context_lock(browser_session.id) do
      worker = Thread.new do
        client.get("/seller")
        client.response.status
      end
      assert worker.join(10), "the dashboard must not wait for the session lock"
      assert_equal 409, worker.value
    end
    client.get("/seller")
    assert_equal 200, client.response.status
  ensure
    worker&.join(10)
  end

  test "a dashboard read waiting for a shop lock observes a committed revocation" do
    @staff = User.create!(email_address: "dashboard-race@example.com", password: "password",
      email_verified_at: Time.current)
    membership = ActsAsTenant.with_tenant(@shop) do
      member = ShopStaffMembership.create!(user: @staff, accepted_at: Time.current)
      member.permissions.create!(permission: "orders", granted_by: @user, granted_at: Time.current)
      member
    end
    client = ActionDispatch::Integration::Session.new(Rails.application)
    client.post("/session", params: { email_address: @staff.email_address, password: "password" })
    client.get("/seller")
    assert_equal 200, client.response.status
    ready = Queue.new
    worker = nil
    Shop.transaction do
      @shop.lock!
      worker = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          ready << connection.select_value("SELECT pg_backend_pid()")
          client.get("/seller")
          client.response.status
        end
      end
      pid = Timeout.timeout(10) { ready.pop }
      Timeout.timeout(10) do
        loop do
          waiting = ActiveRecord::Base.connection.uncached do
            ActiveRecord::Base.connection.select_value("SELECT wait_event_type = 'Lock' FROM pg_stat_activity WHERE pid = #{Integer(pid)}")
          end
          break if waiting
          sleep 0.02
        end
      end
      ActsAsTenant.with_tenant(@shop) do
        membership.update!(status: "revoked", revoked_at: Time.current, revoked_by: @user)
      end
    end
    assert worker.join(10), "the dashboard must finish after revocation"
    assert_equal 404, worker.value
  ensure
    worker&.join(10)
  end
end
