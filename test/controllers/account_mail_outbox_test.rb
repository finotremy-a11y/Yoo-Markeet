require "test_helper"

class AccountMailOutboxTest < ActionDispatch::IntegrationTest
  setup do
    @previous_flag = Rails.configuration.x.account_mail_outbox_enabled
    Rails.configuration.x.account_mail_outbox_enabled = true
    @user = users(:one)
    clear_enqueued_jobs
  end

  teardown do
    Rails.configuration.x.account_mail_outbox_enabled = @previous_flag
    Current.reset
  end

  test "registration saves verification intent and projection atomically without a mail job" do
    assert_difference [ "User.count", "AccountMailDelivery.count", "AccountEmailDelivery.count" ], 1 do
      post registration_path, params: { registration: { email_address: "outbox-registration@example.test",
        password: "password", password_confirmation: "password" } }
    end
    user = User.find_by!(email_address: "outbox-registration@example.test")
    delivery = AccountMailDelivery.find_by!(user:, kind: "email_verification")
    assert_equal user.email_address, delivery.recipient
    assert_equal user.email_verification_token_digest, Digest::SHA256.hexdigest(delivery.token)
    assert_equal user.email_verification_token_expires_at, delivery.expires_at
    assert PersonalNotification.exists?(user:, kind: "account")
    assert_empty ActionMailer::Base.deliveries
    refute enqueued_jobs.any? { |job| job[:job] == ActionMailer::MailDeliveryJob }
    raw = delivery.reload.attributes_before_type_cast.slice("recipient", "token")
    assert_not_includes raw.to_s, delivery.token
    assert_not_includes raw.to_s, delivery.recipient
    registration_response = [ response.status, response.location, flash[:notice] ]
    post registration_path, params: { registration: { email_address: user.email_address,
      password: "password", password_confirmation: "password" } }
    assert_equal registration_response, [ response.status, response.location, flash[:notice] ]
  end

  test "failed outbox write rolls back reset reservation and private projection" do
    original = AccountMailDelivery.method(:create!)
    AccountMailDelivery.define_singleton_method(:create!) { |**| raise IOError, "Synthetic outbox failure" }
    assert_no_difference [ "AccountMailDelivery.count", "AccountEmailDelivery.count", "ServiceNotificationEvent.count", "PersonalNotification.count" ] do
      assert_raises(IOError) { post passwords_path, params: { email_address: @user.email_address } }
    end
    assert_empty ActionMailer::Base.deliveries
  ensure
    AccountMailDelivery.define_singleton_method(:create!, original) if original
  end

  test "a new verification request invalidates the previous link" do
    post registration_path, params: { registration: { email_address: "outbox-resend@example.test",
      password: "password", password_confirmation: "password" } }
    user = User.find_by!(email_address: "outbox-resend@example.test")
    first = AccountMailDelivery.find_by!(user:, kind: "email_verification")
    sign_in_as(user)
    travel 61.seconds do
      post resend_email_verification_path
    end
    second = AccountMailDelivery.where(user:, kind: "email_verification").last
    refute_equal first.id, second.id
    patch confirm_email_verification_path(token: first.token)
    assert_redirected_to new_session_path
    assert_not user.reload.email_verified?
    patch confirm_email_verification_path(token: second.token)
    assert user.reload.email_verified?
  end

  test "reset requests preserve earlier links and confirmed email change revokes them" do
    post passwords_path, params: { email_address: @user.email_address }
    first = AccountMailDelivery.where(user: @user, kind: "password_reset").last
    travel 61.seconds do
      post passwords_path, params: { email_address: @user.email_address }
    end
    second = AccountMailDelivery.where(user: @user, kind: "password_reset").last
    refute_equal first.id, second.id
    assert_equal @user, User.find_by_token_for(:account_mail_password_reset, first.token)
    assert_equal @user, User.find_by_token_for(:account_mail_password_reset, second.token)
    sign_in_as(@user)
    post email_changes_path, params: { email_address: "outbox-new@example.test", current_password: "password" }
    confirmation = AccountMailDelivery.find_by!(user: @user, kind: "email_change_confirmation")
    patch email_change_path(token: confirmation.token)
    assert_redirected_to account_path
    assert_equal "outbox-new@example.test", @user.reload.email_address
    assert_nil User.find_by_token_for(:account_mail_password_reset, first.token)
    assert_nil User.find_by_token_for(:account_mail_password_reset, second.token)
    assert AccountMailDelivery.exists?(user: @user, kind: "email_change_completed")
    @user.update!(email_address: "one@example.com")
    assert_nil User.find_by_token_for(:account_mail_password_reset, first.token)
  end

  test "reset token expires from request and becomes unusable after password change" do
    post passwords_path, params: { email_address: @user.email_address }
    delivery = AccountMailDelivery.find_by!(user: @user, kind: "password_reset")
    token = delivery.token
    travel_to delivery.created_at + 23.hours do
      get edit_password_path(token)
      assert_response :success
    end
    travel_to delivery.expires_at, with_usec: true do
      get edit_password_path(token)
      assert_redirected_to new_password_path
    end
    put password_path(token), params: { password: "new-password", password_confirmation: "new-password" }
    assert_redirected_to new_session_path
    put password_path(token), params: { password: "other-password", password_confirmation: "other-password" }
    assert_redirected_to new_password_path
  end

  test "closing the account invalidates an existing reset link" do
    post passwords_path, params: { email_address: @user.email_address }
    token = AccountMailDelivery.find_by!(user: @user, kind: "password_reset").token
    sign_in_as(@user)
    delete account_path, params: { current_password: "password" }
    assert @user.reload.account_closed_at
    assert_nil User.find_by_token_for(:account_mail_password_reset, token)
    get edit_password_path(token)
    assert_redirected_to new_password_path
  end

  test "account link tokens are filtered from request and redirect logs" do
    post passwords_path, params: { email_address: @user.email_address }
    token = AccountMailDelivery.find_by!(user: @user, kind: "password_reset").token
    output = StringIO.new
    previous_rails_logger = Rails.logger
    previous_controller_logger = ActionController::Base.logger
    logger = ActiveSupport::TaggedLogging.new(ActiveSupport::Logger.new(output, level: :info))
    Rails.logger = logger
    ActionController::Base.logger = logger
    get edit_password_path(token)
    put password_path(token), params: { password: "first", password_confirmation: "second" }
    assert_redirected_to edit_password_path(token)
    assert_includes output.string, "[FILTERED]"
    assert_not_includes output.string, token
  ensure
    Rails.logger = previous_rails_logger if previous_rails_logger
    ActionController::Base.logger = previous_controller_logger if previous_controller_logger
  end

  test "replaced address requests retain independent alerts" do
    @user.update!(secondary_email_address: "outbox-old@example.test", secondary_email_verified_at: Time.current)
    sign_in_as(@user)
    post secondary_email_path, params: { secondary_email_address: "outbox-first@example.test", current_password: "password" }
    first = AccountMailDelivery.find_by!(user: @user, kind: "secondary_email_confirmation")
    travel 61.seconds do
      post secondary_email_path, params: { secondary_email_address: "outbox-second@example.test", current_password: "password" }
    end
    assert_equal 2, AccountMailDelivery.where(user: @user, kind: "secondary_email_alert").count
    assert_equal [ "outbox-old@example.test" ], AccountMailDelivery.where(user: @user, kind: "secondary_email_alert").map(&:recipient).uniq
    patch confirm_secondary_email_path(token: first.token)
    assert_redirected_to new_session_path
    assert_equal "outbox-second@example.test", @user.reload.pending_secondary_email_address
    second = AccountMailDelivery.where(user: @user, kind: "secondary_email_confirmation").last
    patch confirm_secondary_email_path(token: second.token)
    assert_equal "outbox-second@example.test", @user.reload.secondary_email_address
    assert AccountMailDelivery.exists?(user: @user, kind: "secondary_email_added")
  end
end
