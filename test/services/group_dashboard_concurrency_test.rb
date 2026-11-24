require "test_helper"
require "timeout"

class GroupDashboardConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @owner = User.create!(email_address: "group-dashboard-race-owner@example.com", password: "password",
      email_verified_at: Time.current, seller: true)
    @admin = User.create!(email_address: "group-dashboard-race-admin@example.com", password: "password",
      email_verified_at: Time.current)
    @application = SellerApplication.create!(user: @owner, status: "accepted")
    @shop = Shop.create!(user: @owner, seller_application: @application, name: "Ferme concurrente")
    ActsAsTenant.with_tenant(@shop) do
      @group = Group.create!(name: "Groupe concurrent")
      @membership = @group.group_memberships.create!(user: @admin, role: "primary", joined_at: Time.current)
      @group.update!(status: "active")
    end
  end

  teardown do
    Current.reset
    ActsAsTenant.with_tenant(@shop) do
      GroupMembership.where(group_id: @group.id).delete_all
      Group.where(id: @group.id).delete_all
    end
    Session.where(user_id: [ @owner.id, @admin.id ]).delete_all
    @shop.delete
    @application.delete
    @owner.destroy!
    @admin.destroy!
  end

  test "a dashboard read waiting on the shop lock observes an administrator suspension" do
    client = ActionDispatch::Integration::Session.new(Rails.application)
    client.post("/session", params: { email_address: @admin.email_address, password: "password" })
    client.get("/groups/#{@group.id}/admin")
    assert_equal 200, client.response.status
    ready = Queue.new
    worker = nil
    Shop.transaction do
      @shop.lock!
      worker = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          ready << connection.select_value("SELECT pg_backend_pid()")
          client.get("/groups/#{@group.id}/admin")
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
      ActsAsTenant.with_tenant(@shop) { @membership.update!(status: "suspended", suspended_at: Time.current) }
    end
    assert worker.join(10), "the dashboard must finish after suspension"
    assert_equal 404, worker.value
  ensure
    worker&.join(10)
  end
end
