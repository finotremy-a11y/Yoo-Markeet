require "test_helper"
require "timeout"

class RetentionPurgeConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  test "a concurrent committed contestation blocks an awaiting purge on PostgreSQL" do
    assert_equal "PostgreSQL", ActiveRecord::Base.connection.adapter_name
    applicant = User.create!(email_address: "concurrency-#{SecureRandom.hex(8)}@example.com", password: "password")
    admin = User.create!(email_address: "admin-#{SecureRandom.hex(8)}@example.com", password: "password", email_verified_at: Time.current)
    admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Clé")
    MfaRecoveryCode.generate_for!(user: admin)
    PlatformAdminPromotion.call(user: admin)
    admin_session = admin.sessions.create!(mfa_verified_at: Time.current)
    application = SellerApplication.create!(user: applicant, status: "rejected")
    application.events.create!(event_type: "rejected", reason: "Incomplet", occurred_at: 13.months.ago)

    locked = Queue.new
    release = Queue.new
    purge_pid = Queue.new
    hold_thread = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        Current.session = Session.find(admin_session.id)
        SellerApplication.transaction do
          record = SellerApplication.lock.find(application.id)
          RetentionHold.place!(record: record, reason: "Contestation", actor: User.find(admin.id))
          locked << true
          release.pop
        end
      ensure
        Current.reset
      end
    end
    Timeout.timeout(10) { locked.pop }
    purge_thread = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do |connection|
        purge_pid << connection.select_value("SELECT pg_backend_pid()")
        RetentionPurge.new(Time.current).seller_application_rejected(12.months.ago)
      end
    end
    pid = Timeout.timeout(10) { purge_pid.pop }
    Timeout.timeout(10) do
      loop do
        flunk "Purge finished before reaching the locked dossier: #{purge_thread.value.inspect}" unless purge_thread.alive?
        blocking = ActiveRecord::Base.uncached do
          ActiveRecord::Base.connection.select_value("SELECT cardinality(pg_blocking_pids(#{Integer(pid)}))")
        end
        break if blocking.positive?
        sleep 0.01
      end
    end
    release << true
    hold_thread.value
    assert_equal [ 0, 1 ], purge_thread.value
    assert SellerApplication.exists?(application.id)
    assert RetentionHold.active.exists?(record_type: "SellerApplication", record_id: application.id)
  ensure
    release << true if release && hold_thread&.alive?
    hold_thread&.join(5)
    purge_thread&.join(5)
    RetentionHold.where(record_type: "SellerApplication", record_id: application.id).delete_all if application
    SellerApplicationEvent.where(seller_application_id: application.id).delete_all if application
    application&.delete
    admin&.sessions&.destroy_all
    admin&.webauthn_credentials&.destroy_all
    admin&.mfa_recovery_codes&.destroy_all
    admin&.delete
    applicant&.delete
    Current.reset
  end
end
