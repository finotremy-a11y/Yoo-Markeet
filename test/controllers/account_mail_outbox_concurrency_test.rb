require "test_helper"
require "timeout"

class AccountMailOutboxConcurrencyTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false

  setup do
    @previous_flag = Rails.configuration.x.account_mail_outbox_enabled
    Rails.configuration.x.account_mail_outbox_enabled = true
    ActionMailer::Base.deliveries.clear
    @user = User.create!(email_address: "account-outbox-race-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    AccountMailOutbox.password_reset(user: @user, address: @user.email_address)
  end

  teardown do
    Rails.configuration.x.account_mail_outbox_enabled = @previous_flag
    Current.reset
    clear_enqueued_jobs
    PersonalNotification.where(user: @user).delete_all
    ServiceNotificationEvent.where(user: @user).delete_all
    AccountMailDelivery.where(user: @user).delete_all
    AccountEmailDelivery.where(user: @user).delete_all
    @user.sessions.delete_all
    @user.delete
    ActionMailer::Base.deliveries.clear
  end

  test "concurrent uses of one reset link only change the password once" do
    token = AccountMailDelivery.find_by!(user: @user, kind: "password_reset").token
    entered = Queue.new
    release = Queue.new
    original = User.method(:find_by_token_for!)
    User.define_singleton_method(:find_by_token_for!) do |purpose, value|
      result = original.call(purpose, value)
      if purpose == :account_mail_password_reset && value == token
        entered << true
        Timeout.timeout(10) { release.pop }
      end
      result
    end
    threads = %w[first-password second-password].map do |password|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          session = ActionDispatch::Integration::Session.new(Rails.application)
          session.put Rails.application.routes.url_helpers.password_path(token),
            params: { password:, password_confirmation: password }
          session.response.location
        ensure
          Current.reset
        end
      end
    end
    2.times { Timeout.timeout(10) { entered.pop } }
    2.times { release << true }
    locations = threads.map { |thread| Timeout.timeout(15) { thread.value } }
    assert_equal 1, locations.count { |location| location.end_with?("/session/new") }
    assert_equal 1, locations.count { |location| location.end_with?("/passwords/new") }
    assert_equal 1, ServiceNotificationEvent.where(user: @user, kind: "password_changed").count
    assert_equal 1, %w[first-password second-password].count { |password| @user.reload.authenticate(password) }
  ensure
    2.times { release << true } if release
    threads&.each { |thread| thread.join(15) }
    User.define_singleton_method(:find_by_token_for!, original) if original
  end

  test "failed relay enqueue leaves the committed intention for later recovery" do
    clear_enqueued_jobs
    original = AccountMailDeliveryDispatchJob.method(:perform_later)
    reporter = Rails.error
    original_report = reporter.method(:report)
    reports = []
    reporter.define_singleton_method(:report) { |error, **options| reports << [ error, options ] }
    AccountMailDeliveryDispatchJob.define_singleton_method(:perform_later) { |*| false }
    post passwords_path, params: { email_address: "missing@example.test" }
    missing_response = [ response.status, response.location, flash[:notice] ]
    travel 61.seconds do
      post passwords_path, params: { email_address: @user.email_address }
    end
    assert_equal missing_response, [ response.status, response.location, flash[:notice] ]
    deliveries = AccountMailDelivery.where(user: @user, kind: "password_reset").order(:id)
    assert_equal 2, deliveries.count
    assert_equal "pending", deliveries.last.status
    assert_equal 2, ServiceNotificationEvent.where(user: @user, kind: "password_reset_requested").count
    assert_equal 1, reports.size
    assert_instance_of AccountMailDelivery::EnqueueFailed, reports.first.first
    assert_equal "account_mail_relay_enqueue", reports.first.last[:context][:operation]
    assert_not_includes reports.to_s, @user.email_address
    assert_not_includes reports.to_s, deliveries.last.token
    AccountMailDeliveryDispatchJob.define_singleton_method(:perform_later) { |*| raise IOError, "private transport details" }
    travel 122.seconds do
      post passwords_path, params: { email_address: @user.email_address }
    end
    assert_equal missing_response, [ response.status, response.location, flash[:notice] ]
    assert_equal 3, deliveries.count
    assert_equal 2, reports.size
    assert_includes reports.last.first.message, "IOError"
    assert_not_includes reports.to_s, "private transport details"
  ensure
    AccountMailDeliveryDispatchJob.define_singleton_method(:perform_later, original) if original
    reporter.define_singleton_method(:report, original_report) if original_report
  end

  test "relay jobs contain no account address or reset token" do
    delivery = AccountMailDelivery.find_by!(user: @user, kind: "password_reset")
    clear_enqueued_jobs
    AccountMailOutbox.schedule!
    relay = enqueued_jobs.select { |job| job[:job] == AccountMailDeliveryDispatchJob }
    assert relay.any?
    assert_not_includes relay.to_s, delivery.token
    assert_not_includes relay.to_s, @user.email_address
  end

  test "address changes flow through the relay while replaced links are suppressed and alerts survive" do
    @user.update!(secondary_email_address: "old-secondary@example.test", secondary_email_verified_at: Time.current)
    sign_in_as(@user)
    post email_changes_path, params: { email_address: "new-primary@example.test", current_password: "password" }
    primary = AccountMailDelivery.find_by!(user: @user, kind: "email_change_confirmation")
    post secondary_email_path, params: { secondary_email_address: "first-secondary@example.test", current_password: "password" }
    first = AccountMailDelivery.find_by!(user: @user, kind: "secondary_email_confirmation")
    travel 61.seconds
    post secondary_email_path, params: { secondary_email_address: "new-secondary@example.test", current_password: "password" }
    second = AccountMailDelivery.where(user: @user, kind: "secondary_email_confirmation").order(:id).last
    alerts = AccountMailDelivery.where(user: @user, kind: "secondary_email_alert").order(:id).to_a

    clear_enqueued_jobs
    AccountMailDeliveryDispatchJob.perform_now
    perform_enqueued_jobs(only: AccountMailDeliveryJob)
    assert_equal [ "suppressed", "request_replaced" ], [ first.reload.status, first.last_error_code ]
    assert_equal "sent", primary.reload.status
    assert_equal "sent", second.reload.status
    assert alerts.all? { |alert| alert.reload.status == "sent" }
    secondary_alerts = ActionMailer::Base.deliveries.select { |mail| mail.to == [ "old-secondary@example.test" ] }
    assert_equal 2, secondary_alerts.size
    assert secondary_alerts.any? { |mail| mail.text_part.decoded.include?("first-secondary@example.test") }
    assert secondary_alerts.any? { |mail| mail.text_part.decoded.include?("new-secondary@example.test") }

    patch email_change_path(token: primary.token)
    patch confirm_secondary_email_path(token: second.token)
    assert_equal "new-primary@example.test", @user.reload.email_address
    assert_equal "new-secondary@example.test", @user.secondary_email_address
    clear_enqueued_jobs
    AccountMailDeliveryDispatchJob.perform_now
    perform_enqueued_jobs(only: AccountMailDeliveryJob)
    completed = AccountMailDelivery.find_by!(user: @user, kind: "email_change_completed")
    added = AccountMailDelivery.find_by!(user: @user, kind: "secondary_email_added")
    assert_equal "sent", completed.status
    assert_equal "sent", added.status
    assert_equal [ "new-primary@example.test" ], ActionMailer::Base.deliveries.last.to
  end

  test "verification request is sent by the relay and can be confirmed" do
    @user.update!(email_verified_at: nil, unverified_account_expires_at: 30.days.from_now)
    AccountMailOutbox.verification(user: @user)
    delivery = AccountMailDelivery.find_by!(user: @user, kind: "email_verification")

    clear_enqueued_jobs
    AccountMailDeliveryDispatchJob.perform_now
    perform_enqueued_jobs(only: AccountMailDeliveryJob)
    assert_equal "sent", delivery.reload.status
    message = ActionMailer::Base.deliveries.find { |mail| mail.text_part.decoded.include?(delivery.token) }
    assert_equal [ @user.email_address ], message.to
    patch confirm_email_verification_path(token: delivery.token)
    assert @user.reload.email_verified?
  end

  test "reset request is sent by the relay and its link changes the password" do
    delivery = AccountMailDelivery.find_by!(user: @user, kind: "password_reset")
    clear_enqueued_jobs
    AccountMailDeliveryDispatchJob.perform_now
    perform_enqueued_jobs(only: AccountMailDeliveryJob)
    message = ActionMailer::Base.deliveries.sole

    assert_equal "sent", delivery.reload.status
    assert_equal [ @user.email_address ], message.to
    assert_includes message.text_part.decoded, delivery.token
    put password_path(delivery.token), params: { password: "new-password", password_confirmation: "new-password" }
    assert_redirected_to new_session_path
    assert @user.reload.authenticate("new-password")
  end
end
