require "test_helper"
require "timeout"

class PurgeUnverifiedAccountsJobTest < ActiveJob::TestCase
  test "an outbox intention retains an expired unverified account" do
    user = User.create!(email_address: "retained-outbox@example.test", password: "password",
      unverified_account_expires_at: 1.second.ago)
    delivery = AccountMailDelivery.create!(user:, request_key: SecureRandom.uuid, kind: "email_verification",
      recipient_role: "primary", recipient: user.email_address, token: "synthetic-token", expires_at: 1.hour.from_now,
      details: {})

    PurgeUnverifiedAccountsJob.perform_now

    assert User.exists?(user.id)
    assert AccountMailDelivery.exists?(delivery.id)
  end

  test "expired unverified accounts are deleted with associated sessions and delivery counters" do
    expired_user = User.create!(
      email_address: "expired-account@example.com",
      password: "password",
      password_confirmation: "password",
      created_at: 31.days.ago,
      unverified_account_expires_at: 1.second.ago,
      email_verification_token_digest: Digest::SHA256.hexdigest("expired")
    )
    expired_user.sessions.create!
    AccountEmailDelivery.create!(user: expired_user, purpose: "email_verification", created_at: Time.current)
    verified_user = users(:one)

    PurgeUnverifiedAccountsJob.perform_now(at: Time.current)

    assert_nil User.find_by(id: expired_user.id)
    assert_equal 0, Session.where(user_id: expired_user.id).count
    assert_equal 0, AccountEmailDelivery.where(user_id: expired_user.id).count
    assert User.exists?(verified_user.id)
  end

  test "accounts remain until the exact deadline and verified accounts are preserved" do
    deadline = Time.current + 1.hour
    user = User.create!(
      email_address: "not-yet-expired@example.com",
      password: "password",
      password_confirmation: "password",
      unverified_account_expires_at: deadline
    )
    verified_user = users(:one)

    PurgeUnverifiedAccountsJob.perform_now(at: deadline - 1.second)
    assert User.exists?(user.id)

    PurgeUnverifiedAccountsJob.perform_now(at: deadline)
    assert_not User.exists?(user.id)
    assert User.exists?(verified_user.id)
  end

  test "a formerly verified account with a phone contact is preserved without deleting its phone" do
    user = User.create!(email_address: "phone-account@example.com", password: "password", email_verified_at: Time.current)
    contact = UserPhoneContact.create!(user:, phone_number: "+33612345678")
    user.update!(email_verified_at: nil, unverified_account_expires_at: 1.second.ago)

    PurgeUnverifiedAccountsJob.perform_now

    assert User.exists?(user.id)
    assert UserPhoneContact.exists?(contact.id)
    assert_equal "+33612345678", contact.reload.phone_number
  end

  test "retained optional preferences and consent history hold only the affected expired account" do
    retained = User.create!(email_address: "retained-consent@example.com", password: "password",
      unverified_account_expires_at: 1.second.ago)
    eligible = User.create!(email_address: "eligible-consent@example.com", password: "password",
      unverified_account_expires_at: 1.second.ago)
    Current.session = retained.sessions.create!
    preference = NotificationPreferences.update!(actor: retained, category: "promotions", channel: "app", enabled: true)
    proof = preference.notification_preference_events.sole

    PurgeUnverifiedAccountsJob.perform_now

    assert User.exists?(retained.id)
    assert preference.reload.enabled?
    assert NotificationPreferenceEvent.exists?(proof.id)
    assert_equal retained.id, proof.reload.actor_id
    assert_not User.exists?(eligible.id)
  ensure
    Current.reset
  end

  test "retained conversation and message recipient references do not prevent another eligible account purge" do
    retained = User.create!(email_address: "retained-recipient@example.com", password: "password",
      unverified_account_expires_at: 1.second.ago)
    eligible = User.create!(email_address: "eligible-recipient@example.com", password: "password",
      unverified_account_expires_at: 1.second.ago)
    author = users(:one)
    Current.session = author.sessions.create!
    conversation = ConversationWorkflow.create!(actor: author, scope_kind: "direct", subject: "Private", recipient: retained)
    message = MessageWorkflow.publish!(actor: author, conversation:, body: "Retained message", idempotency_key: "retained-recipient")
    participant = conversation.conversation_participants.find_by!(user: retained)
    participant.update!(revoked_at: Time.current)
    notification = MessageNotification.find_by!(message:, recipient: retained)

    PurgeUnverifiedAccountsJob.perform_now

    assert User.exists?(retained.id)
    assert ConversationParticipant.exists?(participant.id)
    assert MessageNotification.exists?(notification.id)
    assert_equal "Retained message", message.reload.body
    assert_not User.exists?(eligible.id)
  ensure
    Current.reset
  end

  test "a new account can be created with the same address after the purge and security logs are untouched" do
    expired_user = User.create!(
      email_address: "returning@example.com",
      password: "password",
      password_confirmation: "password",
      unverified_account_expires_at: 1.second.ago,
      email_verification_token_digest: Digest::SHA256.hexdigest("old-link")
    )
    event = SecurityEvent.create!(
      event_type: "platform_admin_manual_recovery",
      subject_user_id: expired_user.id,
      recorded_by: "Personne de confiance",
      occurred_at: Time.current
    )

    PurgeUnverifiedAccountsJob.perform_now(at: Time.current)

    assert_nil User.find_by(email_address: "returning@example.com")
    assert SecurityEvent.exists?(event.id)

    reborn = User.create!(email_address: "returning@example.com", password: "password", password_confirmation: "password")
    assert_in_delta 30.days.from_now.to_i, reborn.unverified_account_expires_at.to_i, 5
  end

  test "purge deletes private discovery preferences and anonymizes reports" do
    user = User.create!(email_address: "expired@example.com", password: "password", password_confirmation: "password",
      unverified_account_expires_at: 1.second.ago)
    seller = users(:one)
    application = SellerApplication.create!(user: seller, status: "accepted")
    seller.update!(seller: true)
    shop = Shop.create!(user: seller, seller_application: application, name: "Ferme")
    report = ActsAsTenant.with_tenant(shop) do
      product = Product.create!(name: "Pomme", published: true)
      ProductFavorite.create!(user: user, product: product)
      ShopFollow.create!(user: user)
      ProductReport.create!(product: product, reporter: user, category: "third_party_rights", reason: "À examiner")
    end
    PurgeUnverifiedAccountsJob.perform_now
    assert_not User.exists?(user.id)
    ActsAsTenant.with_tenant(shop) do
      assert_nil report.reload.reporter_id
      assert_empty ProductFavorite.where(user_id: user.id)
      assert_empty ShopFollow.where(user_id: user.id)
    end
  end

  class PurgeUnverifiedAccountsConcurrencyTest < ActiveJob::TestCase
    self.use_transactional_tests = false
    self.fixture_table_names = []
    parallelize(workers: 1)

    test "purge waiting on an account preserves a verification committed first" do
      assert_operator ActiveRecord::Base.connection_pool.size, :>=, 2
      deadline = 5.minutes.from_now
      user = User.create!(email_address: "purge-race-#{SecureRandom.hex(6)}@example.test",
        password: "password", unverified_account_expires_at: deadline)
      worker = nil
      backend_pid = Queue.new
      connection = ActiveRecord::Base.connection

      User.transaction do
        user.lock!
        user.update!(email_verified_at: Time.current, unverified_account_expires_at: nil)
        blocker_pid = Integer(connection.select_value("SELECT pg_backend_pid()"))
        worker = Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do |worker_connection|
            backend_pid << Integer(worker_connection.select_value("SELECT pg_backend_pid()"))
            PurgeUnverifiedAccountsJob.perform_now(at: deadline)
          end
        end
        wait_for_blocker(connection, blocker_pid, Timeout.timeout(10) { backend_pid.pop })
      end

      Timeout.timeout(30) { worker.value }
      assert user.reload.email_verified?
      assert_nil user.unverified_account_expires_at
    ensure
      worker&.join(30)
      user&.delete
    end

    test "verification waiting on an account cannot update it after purge commits" do
      assert_operator ActiveRecord::Base.connection_pool.size, :>=, 2
      deadline = 5.minutes.from_now
      user = User.create!(email_address: "purge-race-#{SecureRandom.hex(6)}@example.test",
        password: "password", unverified_account_expires_at: deadline)
      worker = nil
      backend_pid = Queue.new
      connection = ActiveRecord::Base.connection

      User.transaction do
        user.lock!
        PurgeUnverifiedAccountsJob.perform_now(at: deadline)
        blocker_pid = Integer(connection.select_value("SELECT pg_backend_pid()"))
        worker = Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do |worker_connection|
            stale_user = User.find(user.id)
            backend_pid << Integer(worker_connection.select_value("SELECT pg_backend_pid()"))
            begin
              stale_user.with_lock do
                stale_user.update!(email_verified_at: Time.current, unverified_account_expires_at: nil)
              end
              :verified
            rescue ActiveRecord::RecordNotFound
              :deleted
            end
          end
        end
        wait_for_blocker(connection, blocker_pid, Timeout.timeout(10) { backend_pid.pop })
      end

      assert_equal :deleted, Timeout.timeout(30) { worker.value }
      assert_not User.exists?(user.id)
    ensure
      worker&.join(30)
      user&.delete if user&.persisted?
    end

    private
      def wait_for_blocker(connection, blocker_pid, worker_pid)
        sql = ActiveRecord::Base.sanitize_sql_array([ "SELECT ? = ANY(pg_blocking_pids(?))", blocker_pid, worker_pid ])
        Timeout.timeout(10) do
          connection.uncached do
            sleep 0.02 until connection.select_value(sql)
          end
        end
      end
  end
end
