require "test_helper"

class AccountMailDeliveryJobTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  # Claims must be committed before the send transaction, so this test commits for real.
  self.use_transactional_tests = false

  setup do
    # Mirrors the definition the User model is expected to provide.
    unless User.token_definitions.key?(:account_mail_password_reset)
      User.generates_token_for(:account_mail_password_reset, expires_in: 24.hours) do
        [ password_salt&.last(10), account_mail_password_reset_generation ]
      end
    end
    @previous_flag = Rails.configuration.x.account_mail_outbox_enabled
    Rails.configuration.x.account_mail_outbox_enabled = true
    clear_enqueued_jobs
    ActionMailer::Base.deliveries.clear
    @users = []
    @user = create_user("outbox-job@example.test", verified: true)
  end

  teardown do
    Rails.configuration.x.account_mail_outbox_enabled = @previous_flag
    AccountMailDelivery.where(user_id: @users.map(&:id)).delete_all
    User.where(id: @users.map(&:id)).delete_all
    ActionMailer::Base.deliveries.clear
    clear_enqueued_jobs
  end

  test "both jobs refuse to act when the outbox, the test transport or the environment guard is not satisfied" do
    delivery = create_alert

    Rails.configuration.x.account_mail_outbox_enabled = nil
    assert_raises(AccountMailDelivery::TransportUnavailable) { AccountMailDeliveryDispatchJob.perform_now }
    assert_raises(AccountMailDelivery::TransportUnavailable) { AccountMailDeliveryJob.perform_now(delivery.id) }

    Rails.configuration.x.account_mail_outbox_enabled = true
    AccountMailer.delivery_method = :smtp
    begin
      assert_raises(AccountMailDelivery::TransportUnavailable) { AccountMailDeliveryJob.perform_now(delivery.id) }
    ensure
      AccountMailer.delivery_method = :test
    end
    Rails.env.define_singleton_method(:test?) { false }
    begin
      assert_raises(AccountMailDelivery::TransportUnavailable) { AccountMailDeliveryDispatchJob.perform_now }
    ensure
      Rails.env.singleton_class.remove_method(:test?)
    end
    AccountMailDelivery.transaction do
      assert_raises(AccountMailDelivery::TransportUnavailable) { AccountMailDeliveryJob.perform_now(delivery.id) }
    end

    assert_equal "pending", delivery.reload.status
    assert_equal 0, delivery.attempts
    assert_empty ActionMailer::Base.deliveries
    assert_no_enqueued_jobs
  end

  test "real addresses are refused by the relay and the worker" do
    user = create_user("outbox-real@farm-example.fr", verified: true)
    delivery = create_alert(user:, recipient: user.email_address)

    assert_raises(AccountMailDelivery::TransportUnavailable) { AccountMailDeliveryDispatchJob.perform_now }
    assert_raises(AccountMailDelivery::TransportUnavailable) { AccountMailDeliveryJob.perform_now(delivery.id) }
    assert_equal "pending", delivery.reload.status
    assert_no_enqueued_jobs
    assert_empty ActionMailer::Base.deliveries
  end

  test "relay enqueues only the id, redispatches lost jobs and duplicates send once" do
    delivery = create_alert

    AccountMailDeliveryDispatchJob.perform_now
    assert_enqueued_with(job: AccountMailDeliveryJob, args: [ delivery.id ])
    assert_operator delivery.reload.next_attempt_at, :>, Time.current

    AccountMailDeliveryDispatchJob.perform_now
    assert_enqueued_jobs 1, only: AccountMailDeliveryJob

    travel AccountMailDelivery::REDISPATCH_DELAY + 1.second do
      AccountMailDeliveryDispatchJob.perform_now
    end
    assert_enqueued_jobs 2, only: AccountMailDeliveryJob

    perform_enqueued_jobs(only: AccountMailDeliveryJob)
    assert_equal 1, ActionMailer::Base.deliveries.size
    assert_equal "sent", delivery.reload.status
    assert_equal 1, delivery.attempts
  end

  test "email verification link is sent once with the real deadline in both parts" do
    token = "synthetic-verification-token"
    expires_at = Time.utc(2027, 1, 15, 10, 30)
    travel_to Time.utc(2027, 1, 14, 12) do
      @user.update!(email_verified_at: nil, unverified_account_expires_at: 30.days.from_now,
        email_verification_token_digest: Digest::SHA256.hexdigest(token), email_verification_token_expires_at: expires_at)
      delivery = create_link("email_verification", "primary", token:, expires_at:)

      AccountMailDeliveryJob.perform_now(delivery.id)
      AccountMailDeliveryJob.perform_now(delivery.id)

      assert_equal 1, ActionMailer::Base.deliveries.size
      email = ActionMailer::Base.deliveries.last
      assert_equal [ @user.email_address ], email.to
      assert_nil email.cc
      assert_nil email.bcc
      url = "http://example.com/email_verifications/#{token}"
      [ email.text_part, email.html_part ].each do |part|
        assert_includes part.decoded, token
        assert_includes part.decoded, "15/01/2027 à 11:30 (heure de Paris)"
      end
      assert_includes email.text_part.decoded, url
      assert_equal "sent", delivery.reload.status
    end
  end

  test "email verification shows the account expiry when it is earlier than the link expiry" do
    token = "synthetic-early-account-expiry"
    travel_to Time.utc(2027, 1, 14, 12) do
      @user.update!(email_verified_at: nil, unverified_account_expires_at: Time.utc(2027, 1, 14, 18),
        email_verification_token_digest: Digest::SHA256.hexdigest(token), email_verification_token_expires_at: 24.hours.from_now)
      delivery = create_link("email_verification", "primary", token:, expires_at: 24.hours.from_now)

      AccountMailDeliveryJob.perform_now(delivery.id)

      email = ActionMailer::Base.deliveries.sole
      [ email.text_part, email.html_part ].each { |part| assert_includes part.decoded, "14/01/2027 à 19:00 (heure de Paris)" }
    end
  end

  test "worker debug logs do not contain the link token or recipient" do
    delivery = create_reset
    output = StringIO.new
    logger = ActiveSupport::TaggedLogging.new(ActiveSupport::Logger.new(output, level: :debug))
    components = [ Rails, ActiveJob::Base, ActionMailer::Base, ActiveRecord::Base ]
    previous_loggers = components.map(&:logger)
    components.each { |component| component.logger = logger }

    AccountMailDeliveryJob.perform_now(delivery.id)

    assert_equal "sent", delivery.reload.status
    assert_not_includes output.string, delivery.token
    assert_not_includes output.string, delivery.recipient
  ensure
    components&.zip(previous_loggers)&.each { |component, previous| component.logger = previous }
  end

  test "replaced or expired links are suppressed without sending or erasing" do
    token = "synthetic-change-token"
    @user.update!(pending_email_address: "new-address@example.test", email_change_token_digest: Digest::SHA256.hexdigest(token),
      email_change_token_expires_at: 24.hours.from_now)
    replaced = create_link("email_change_confirmation", "pending_primary", token:, recipient: "new-address@example.test")
    @user.update!(email_change_token_digest: Digest::SHA256.hexdigest("newer-token"))
    expired = create_link("secondary_email_confirmation", "pending_secondary", token: "synthetic-expired",
      recipient: "secondary@example.test", expires_at: 1.minute.from_now)

    AccountMailDeliveryJob.perform_now(replaced.id)
    travel 2.minutes do
      AccountMailDeliveryJob.perform_now(expired.id)
    end

    assert_empty ActionMailer::Base.deliveries
    assert_equal [ "suppressed", "request_replaced" ], [ replaced.reload.status, replaced.last_error_code ]
    assert_equal [ "suppressed", "expired" ], [ expired.reload.status, expired.last_error_code ]
    assert_equal token, replaced.token
  end

  test "a link is suppressed exactly at its deadline" do
    delivery = create_reset

    travel_to delivery.expires_at, with_usec: true do
      AccountMailDeliveryJob.perform_now(delivery.id)
    end

    assert_empty ActionMailer::Base.deliveries
    assert_equal [ "suppressed", "expired" ], [ delivery.reload.status, delivery.last_error_code ]
  end

  test "alerts keep their snapshot after the request is replaced" do
    @user.update!(pending_email_address: "first-request@example.test")
    alert = create_alert(kind: "email_change_alert", details: { new_address: "first-request@example.test" })
    @user.update!(pending_email_address: "second-request@example.test", email_address: "renamed@example.test")

    AccountMailDeliveryJob.perform_now(alert.id)

    email = ActionMailer::Base.deliveries.sole
    assert_equal [ "outbox-job@example.test" ], email.to
    assert_includes email.text_part.decoded, "first-request@example.test"
    assert_not_includes email.text_part.decoded, "second-request@example.test"
    assert_equal "sent", alert.reload.status
  end

  test "several password reset links stay valid until the generation changes" do
    first = create_reset
    second = create_reset

    AccountMailDeliveryJob.perform_now(first.id)
    @user.update!(account_mail_password_reset_generation: @user.account_mail_password_reset_generation + 1)
    AccountMailDeliveryJob.perform_now(second.id)

    email = ActionMailer::Base.deliveries.sole
    assert_includes email.text_part.decoded, "http://example.com/passwords/#{first.token}/edit"
    assert_equal "sent", first.reload.status
    assert_equal [ "suppressed", "token_invalid" ], [ second.reload.status, second.last_error_code ]
  end

  test "password reset is suppressed when the primary address changed or the account is closed" do
    changed = create_reset
    closed_user = create_user("outbox-closed@example.test", verified: true)
    closed = create_reset(user: closed_user)
    @user.update!(email_address: "renamed@example.test")
    closed_user.update!(account_closed_at: Time.current)

    AccountMailDeliveryJob.perform_now(changed.id)
    AccountMailDeliveryJob.perform_now(closed.id)

    assert_empty ActionMailer::Base.deliveries
    assert_equal "recipient_changed", changed.reload.last_error_code
    assert_equal "account_closed", closed.reload.last_error_code
  end

  test "the user stays locked during emission" do
    delivery = create_alert
    lock_attempt = nil
    interceptor = Class.new do
      define_singleton_method(:delivering_email) do |_message|
        lock_attempt = Thread.new do
          User.connection_pool.with_connection do
            User.transaction { User.lock("FOR UPDATE NOWAIT").find(delivery.user_id) }
            :acquired
          rescue ActiveRecord::LockWaitTimeout, ActiveRecord::StatementInvalid
            :blocked
          end
        end.value
      end
    end
    ActionMailer::Base.register_interceptor(interceptor)
    begin
      AccountMailDeliveryJob.perform_now(delivery.id)
    ensure
      ActionMailer::Base.unregister_interceptor(interceptor)
    end

    assert_equal :blocked, lock_attempt
    assert_equal "sent", delivery.reload.status
  end

  test "transport errors become unknown, raise and are never replayed" do
    delivery = create_alert
    failing = Class.new { def self.delivering_email(_message) = raise(Net::ReadTimeout) }
    ActionMailer::Base.register_interceptor(failing)
    begin
      assert_raises(AccountMailDelivery::DeliveryUncertain) { AccountMailDeliveryJob.perform_now(delivery.id) }
    ensure
      ActionMailer::Base.unregister_interceptor(failing)
    end

    assert_equal [ "unknown", "transport_error:Net::ReadTimeout" ], [ delivery.reload.status, delivery.last_error_code ]
    AccountMailDeliveryJob.perform_now(delivery.id)
    AccountMailDeliveryDispatchJob.perform_now
    assert_empty ActionMailer::Base.deliveries
    assert_no_enqueued_jobs
  end

  test "a delivery silently disabled by an interceptor becomes unknown, never sent" do
    delivery = create_alert
    silencer = Class.new { def self.delivering_email(message) = message.perform_deliveries = false }
    ActionMailer::Base.register_interceptor(silencer)
    begin
      assert_raises(AccountMailDelivery::DeliveryUncertain) { AccountMailDeliveryJob.perform_now(delivery.id) }
    ensure
      ActionMailer::Base.unregister_interceptor(silencer)
    end

    assert_empty ActionMailer::Base.deliveries
    assert_equal [ "unknown", "delivery_unconfirmed" ], [ delivery.reload.status, delivery.last_error_code ]
  end

  test "transport disabled after the claim becomes unknown, never sent" do
    delivery = create_alert
    job = AccountMailDeliveryJob.new(delivery.id)
    job.define_singleton_method(:claim) do |id|
      super(id).tap { AccountMailer.perform_deliveries = false }
    end
    begin
      assert_raises(AccountMailDelivery::DeliveryUncertain) { job.perform_now }
    ensure
      AccountMailer.perform_deliveries = true
    end

    assert_empty ActionMailer::Base.deliveries
    assert_equal [ "unknown", "transport_disabled" ], [ delivery.reload.status, delivery.last_error_code ]
  end

  test "a journal failure after emission leaves the durable claim, which becomes unknown and is never resent" do
    delivery = create_alert
    job = AccountMailDeliveryJob.new(delivery.id)
    job.define_singleton_method(:finish) do |record, status, code, error = nil|
      raise ActiveRecord::StatementInvalid, "synthetic journal failure" if status == "sent"

      super(record, status, code, error)
    end

    assert_raises(ActiveRecord::StatementInvalid) { job.perform_now }
    assert_equal 1, ActionMailer::Base.deliveries.size
    assert_equal [ "sending", 1 ], [ delivery.reload.status, delivery.attempts ]

    AccountMailDeliveryJob.perform_now(delivery.id)
    AccountMailDeliveryDispatchJob.perform_now
    assert_equal "sending", delivery.reload.status
    travel AccountMailDelivery::SENDING_TIMEOUT + 1.second do
      AccountMailDeliveryDispatchJob.perform_now
    end

    assert_equal [ "unknown", "sending_timeout" ], [ delivery.reload.status, delivery.last_error_code ]
    assert_equal 1, ActionMailer::Base.deliveries.size
    assert_no_enqueued_jobs
  end

  private
    def create_user(email_address, verified:)
      User.create!(email_address:, password: "secret-password-1", email_verified_at: (Time.current if verified)).tap { |user| @users << user }
    end

    def create_alert(user: @user, recipient: user.email_address, kind: "secondary_email_added", details: {})
      AccountMailDelivery.create!(user:, request_key: SecureRandom.uuid, kind:, recipient_role: "primary", recipient:, details:)
    end

    def create_link(kind, role, token:, recipient: @user.email_address, expires_at: 24.hours.from_now)
      AccountMailDelivery.create!(user: @user, request_key: SecureRandom.uuid, kind:, recipient_role: role, recipient:,
        token:, expires_at:)
    end

    def create_reset(user: @user)
      AccountMailDelivery.create!(user:, request_key: SecureRandom.uuid, kind: "password_reset", recipient_role: "primary",
        recipient: user.email_address, token: user.generate_token_for(:account_mail_password_reset), expires_at: 24.hours.from_now)
    end
end
