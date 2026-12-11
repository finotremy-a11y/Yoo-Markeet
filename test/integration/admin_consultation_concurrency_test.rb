require "test_helper"
require "timeout"

class AdminConsultationConcurrencyTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false

  test "account consultation waiting for a committed role revocation does not disclose or audit" do
    admin = User.create!(email_address: "consultation-concurrency@example.test", password: "password",
      email_verified_at: Time.current)
    admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Synthetic key")
    MfaRecoveryCode.generate_for!(user: admin)
    PlatformAdminPromotion.call(user: admin)
    sign_in_as(admin)
    Current.session.update!(mfa_verified_at: Time.current)
    post access_admin_accounts_path, params: { access_reason: "Synthetic concurrency" }
    assert_redirected_to admin_accounts_path

    original = AdminAccountPolicy::Scope.instance_method(:resolve)
    ready = Queue.new
    proceed = Queue.new
    AdminAccountPolicy::Scope.define_method(:resolve) do
      original.bind_call(self).tap do
        if Thread.current[:consultation_concurrency]
          ready << ActiveRecord::Base.connection.select_value("SELECT pg_backend_pid()")
          Timeout.timeout(10) { proceed.pop }
        end
      end
    end
    worker = Thread.new do
      Thread.current[:consultation_concurrency] = true
      get admin_accounts_path
      [ response.status, response.body ]
    ensure
      Current.reset
    end
    pid = Timeout.timeout(10) { ready.pop }
    before = PlatformAdminAccessLog.where(actor_id: admin.id).count
    User.transaction do
      admin.lock!
      admin.update!(platform_admin: false)
      proceed << true
      sql = ActiveRecord::Base.sanitize_sql_array([ "SELECT cardinality(pg_blocking_pids(?))", pid ])
      ActiveRecord::Base.uncached do
        Timeout.timeout(10) { sleep 0.02 until ActiveRecord::Base.connection.select_value(sql).to_i.positive? }
      end
    end
    status, body = Timeout.timeout(30) { worker.value }
    assert_equal 403, status
    assert_not_includes body, users(:one).email_address
    assert_not_includes body, "data-admin-account"
    assert_equal before, PlatformAdminAccessLog.where(actor_id: admin.id).count
    paths = [ admin_dashboard_path, admin_communication_moderation_events_path, admin_communication_deliveries_path ]
    paths.each { |path| assert_not_includes body, "href=\"#{path}\"" }
    writes = []
    subscriber = lambda do |_name, _start, _finish, _id, payload|
      sql = payload[:sql].to_s
      writes << sql if sql.match?(/\A\s*(?:INSERT|UPDATE|DELETE|TRUNCATE|MERGE)\b/i)
    end
    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      assert_no_enqueued_jobs do
        assert_no_difference "ActionMailer::Base.deliveries.size" do
          paths.each do |path|
            get path
            assert_response :forbidden
            assert_select "main a[href=?]", path, count: 0
          end
        end
      end
    end
    assert_empty writes, "Unexpected SQL writes: #{writes.map { _1.split.first }}"
    assert_equal before, PlatformAdminAccessLog.where(actor_id: admin.id).count
  ensure
    proceed << true if proceed && worker&.alive?
    worker&.join(30)
    AdminAccountPolicy::Scope.define_method(:resolve, original) if original
    Current.reset
    admin&.destroy!
  end
end
