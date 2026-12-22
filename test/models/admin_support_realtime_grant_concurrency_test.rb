require "test_helper"
require "timeout"

class AdminSupportRealtimeGrantConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @original_opt_in = ENV["ADMIN_SUPPORT_GRANT_CLEANUP_ISOLATED_TEST"]
    ENV["ADMIN_SUPPORT_GRANT_CLEANUP_ISOLATED_TEST"] = "1"
  end

  teardown do
    ENV["ADMIN_SUPPORT_GRANT_CLEANUP_ISOLATED_TEST"] = @original_opt_in
  end

  test "cleanup rechecks expiration after a concurrent renewal commits" do
    admin = User.create!(email_address: "grant-cleanup-race-admin@example.com", password: "password",
      email_verified_at: Time.current)
    admin.update_columns(platform_admin: true)
    customer = User.create!(email_address: "grant-cleanup-race-customer@example.com", password: "password",
      email_verified_at: Time.current)
    session = admin.sessions.create!(mfa_verified_at: Time.current, last_activity_at: Time.current,
      admin_moderation_generation: 1)
    conversation = Conversation.create!(scope_kind: "support", subject: "Support", created_by: customer)
    grant = AdminSupportRealtimeGrant.create!(session:, conversation:, generation: 1, expires_at: 1.minute.ago)
    reader, writer = IO.pipe
    worker = nil

    User.transaction do
      admin.lock!("FOR NO KEY UPDATE")
      session.lock!
      conversation.lock!
      grant.lock!
      code = <<~RUBY
        $stdout.sync = true
        puts ActiveRecord::Base.connection.select_value("SELECT pg_backend_pid()")
        puts "DELETED:\#{AdminSupportRealtimeGrant.delete_expired!}"
      RUBY
      worker = Process.spawn(RbConfig.ruby, "bin/rails", "runner", code, out: writer)
      writer.close
      pid = Integer(Timeout.timeout(20) { reader.gets })
      Timeout.timeout(10) do
        sleep 0.01 until ActiveRecord::Base.connection.uncached {
          ActiveRecord::Base.connection.select_value(
            "SELECT wait_event_type = 'Lock' FROM pg_stat_activity WHERE pid = #{Integer(pid)}"
          )
        }
      end
      session.update!(admin_moderation_generation: 2)
      grant.update!(generation: 2, expires_at: 10.minutes.from_now)
    end
    output = Timeout.timeout(10) { reader.read }
    _pid, status = Process.wait2(worker)
    worker = nil
    assert status.success?
    assert_equal "DELETED:0\n", output
    assert_equal 2, grant.reload.generation
    assert_operator grant.expires_at, :>, Time.current
  ensure
    if worker
      Process.kill("TERM", worker)
      Process.wait(worker)
    end
    reader&.close
    writer&.close unless writer&.closed?
    conversation&.destroy!
    admin&.destroy!
    customer&.destroy!
    Current.reset
  end

  test "a renewal waiting for cleanup creates a new active grant" do
    admin = User.create!(email_address: "grant-cleanup-recreate-admin@example.com", password: "password",
      email_verified_at: Time.current)
    admin.update_columns(platform_admin: true)
    customer = User.create!(email_address: "grant-cleanup-recreate-customer@example.com", password: "password",
      email_verified_at: Time.current)
    session = admin.sessions.create!(mfa_verified_at: Time.current, last_activity_at: Time.current,
      admin_moderation_generation: 2)
    conversation = Conversation.create!(scope_kind: "support", subject: "Support", created_by: customer)
    grant = AdminSupportRealtimeGrant.create!(session:, conversation:, generation: 1, expires_at: 1.minute.ago)
    reader, writer = IO.pipe
    worker = nil

    AdminSupportRealtimeGrant.transaction do
      assert_equal 1, AdminSupportRealtimeGrant.delete_expired!
      code = <<~RUBY
        $stdout.sync = true
        puts ActiveRecord::Base.connection.select_value("SELECT pg_backend_pid()")
        User.transaction do
          actor = User.lock("FOR NO KEY UPDATE").find(ENV.fetch("CLEANUP_ADMIN"))
          session = Session.lock.find_by!(id: ENV.fetch("CLEANUP_SESSION"), user_id: actor.id)
          conversation = Conversation.lock.find(ENV.fetch("CLEANUP_CONVERSATION"))
          grant = AdminSupportRealtimeGrant.lock.find_or_initialize_by(session:, conversation:)
          grant.update!(generation: session.admin_moderation_generation, expires_at: 10.minutes.from_now)
        end
        puts "RENEWED"
      RUBY
      worker = Process.spawn({ "CLEANUP_ADMIN" => admin.id.to_s, "CLEANUP_SESSION" => session.id.to_s,
        "CLEANUP_CONVERSATION" => conversation.id.to_s }, RbConfig.ruby, "bin/rails", "runner", code, out: writer)
      writer.close
      pid = Integer(Timeout.timeout(20) { reader.gets })
      Timeout.timeout(10) do
        sleep 0.01 until ActiveRecord::Base.connection.uncached {
          ActiveRecord::Base.connection.select_value(
            "SELECT wait_event_type = 'Lock' FROM pg_stat_activity WHERE pid = #{Integer(pid)}"
          )
        }
      end
    end
    output = Timeout.timeout(10) { reader.read }
    _pid, status = Process.wait2(worker)
    worker = nil
    assert status.success?
    assert_equal "RENEWED\n", output
    renewed = AdminSupportRealtimeGrant.find_by!(session:, conversation:)
    assert_not_equal grant.id, renewed.id
    assert_equal 2, renewed.generation
    assert_operator renewed.expires_at, :>, Time.current
  ensure
    if worker
      Process.kill("TERM", worker)
      Process.wait(worker)
    end
    reader&.close
    writer&.close unless writer&.closed?
    conversation&.destroy!
    admin&.destroy!
    customer&.destroy!
    Current.reset
  end
end
