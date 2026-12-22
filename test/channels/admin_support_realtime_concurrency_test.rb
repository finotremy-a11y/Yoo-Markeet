require "test_helper"
require "timeout"

class AdminSupportRealtimeConcurrencyTest < ActionCable::Channel::TestCase
  tests AdminSupportConversationChannel
  self.use_transactional_tests = false

  test "a committed role revocation wins against a waiting transmission" do
    admin = User.create!(email_address: "concurrent-admin-live@example.com", password: "password",
      email_verified_at: Time.current)
    admin.update_columns(platform_admin: true)
    customer = User.create!(email_address: "concurrent-admin-customer@example.com", password: "password",
      email_verified_at: Time.current)
    admin_session = admin.sessions.create!(mfa_verified_at: Time.current, last_activity_at: Time.current,
      admin_moderation_generation: 1)
    conversation = Conversation.create!(scope_kind: "support", subject: "Support", created_by: customer)
    AdminSupportRealtimeGrant.create!(session: admin_session, conversation:, generation: 1, expires_at: 10.minutes.from_now)
    stub_connection current_user: admin, current_session_id: admin_session.id
    subscribe conversation_id: conversation.id
    assert subscription.confirmed?
    reader, writer = IO.pipe
    worker = nil

    User.transaction do
      admin.lock!
      code = <<~RUBY
        $stdout.sync = true
        puts ActiveRecord::Base.connection.select_value("SELECT pg_backend_pid()")
        channel = AdminSupportConversationChannel.allocate
        channel.instance_variable_set(:@conversation_id, ENV.fetch("RT_CONVERSATION").to_i)
        channel.instance_variable_set(:@stream_key, [ENV.fetch("RT_CONVERSATION").to_i, ENV.fetch("RT_SESSION").to_i, 1])
        connection = Struct.new(:current_session_id) { def close; end }.new(ENV.fetch("RT_SESSION").to_i)
        actor = Struct.new(:id).new(ENV.fetch("RT_ADMIN").to_i)
        channel.define_singleton_method(:current_user) { actor }
        channel.define_singleton_method(:connection) { connection }
        channel.define_singleton_method(:stop_all_streams) {}
        channel.define_singleton_method(:transmit) { |_| puts "TRANSMITTED" }
        channel.send(:deliver_refresh)
        puts "FINISHED"
      RUBY
      worker = Process.spawn({ "RT_ADMIN" => admin.id.to_s, "RT_SESSION" => admin_session.id.to_s,
        "RT_CONVERSATION" => conversation.id.to_s }, RbConfig.ruby, "bin/rails", "runner", code, out: writer)
      writer.close
      pid = Integer(Timeout.timeout(20) { reader.gets })
      Timeout.timeout(10) do
        sleep 0.01 until ActiveRecord::Base.connection.uncached {
          ActiveRecord::Base.connection.select_value(
            "SELECT wait_event_type = 'Lock' FROM pg_stat_activity WHERE pid = #{Integer(pid)}"
          )
        }
      end
      admin.update_columns(platform_admin: false)
    end
    output = Timeout.timeout(10) { reader.read }
    _pid, status = Process.wait2(worker)
    worker = nil
    assert status.success?
    assert_equal "FINISHED\n", output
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
