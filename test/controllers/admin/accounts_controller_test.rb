require "test_helper"

class Admin::AccountsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @admin = users(:one)
    @admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Accounts key")
    MfaRecoveryCode.generate_for!(user: @admin)
    PlatformAdminPromotion.call(user: @admin)
    sign_in_admin
    @active = create_user("active")
    @suspended = create_user("suspended")
    @suspended.update!(moderation_suspended_at: Time.current)
    @closed = create_user("closed")
    @closed.update!(account_closed_at: Time.current, moderation_suspended_at: Time.current)
  end

  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "dedicated reason is required and access is private" do
    post access_admin_shops_path, params: { access_reason: "Other consultation" }
    assert_no_difference "PlatformAdminAccessLog.count" do
      get admin_accounts_path
    end
    assert_response :success
    assert_select "textarea[name=access_reason][required][maxlength='500']"
    assert_no_accounts
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_equal "no-referrer", response.headers["Referrer-Policy"]
    assert_select "meta[name=turbo-cache-control][content=no-cache]"
  end

  test "anonymous and non administrator are refused and MFA and session are required" do
    sign_out
    get admin_accounts_path
    assert_redirected_to new_session_path
    post access_admin_accounts_path, params: { access_reason: "Synthetic consultation" }
    assert_redirected_to new_session_path
    sign_in_as(@active)
    Current.session.update!(mfa_verified_at: Time.current)
    assert_no_difference "PlatformAdminAccessLog.count" do
      get admin_accounts_path
      assert_response :forbidden
      post access_admin_accounts_path, params: { access_reason: "Synthetic consultation" }
      assert_response :forbidden
    end
    assert_empty AdminAccountPolicy::Scope.new(@active, User).resolve
    sign_in_admin
    grant_access
    Current.session.update!(mfa_verified_at: nil)
    get admin_accounts_path
    assert_redirected_to new_session_path
    sign_in_admin
    grant_access
    Current.session.destroy!
    get admin_accounts_path
    assert_redirected_to new_session_path
    assert_no_accounts
  end

  test "invalid expired and session bound reasons do not disclose" do
    [ "", " ", "x" * 501, { invalid: "shape" } ].each do |reason|
      grant_access
      post access_admin_accounts_path, params: { access_reason: reason }
      get admin_accounts_path
      assert_no_accounts
    end
    grant_access
    travel 10.minutes do
      get admin_accounts_path
      assert_no_accounts
    end
    grant_access
    sign_in_admin
    get admin_accounts_path
    assert_no_accounts
  end

  test "states and closed addresses are filtered and each visible account is journaled" do
    grant_access
    before = User.order(:id).map(&:attributes)
    assert_no_enqueued_jobs do
      assert_no_difference "ActionMailer::Base.deliveries.size" do
        assert_difference "PlatformAdminAccessLog.count", User.count + 1 do
          get admin_accounts_path(status: "all")
        end
      end
    end
    assert_response :success
    assert_equal before, User.order(:id).map(&:attributes)
    assert_includes response.body, @active.email_address
    assert_includes response.body, @suspended.email_address
    assert_not_includes response.body, @closed.email_address
    assert_select "[data-admin-account=?]", @closed.id.to_s, text: /#{Regexp.escape(I18n.t("accounts.closed_display_name"))}/
    logs = PlatformAdminAccessLog.order(:id).last(User.count + 1)
    assert_equal "UserPage", logs.first.subject_type
    assert_equal css_select("[data-admin-account]").map { _1["data-admin-account"] }, logs.drop(1).map(&:subject_id)
    assert logs.all? { _1.reason == "Synthetic consultation" && _1.actor_id == @admin.id }
    assert_not_includes logs.map(&:attributes).to_s, @active.email_address
    get admin_accounts_path(status: "suspended")
    assert_select "[data-admin-account=?]", @suspended.id.to_s, count: 1
    assert_select "[data-admin-account=?]", @closed.id.to_s, count: 0
    get admin_accounts_path(status: "closed")
    assert_select "[data-admin-account=?]", @closed.id.to_s, count: 1
    assert_not_includes response.body, @closed.email_address
  end

  test "pagination and invalid filters retain the boundary of audited disclosure" do
    21.times { |index| create_user("page#{index}") }
    expected = User.order(created_at: :desc, id: :desc).pluck(:id).map(&:to_s)
    grant_access
    assert_difference "PlatformAdminAccessLog.count", 21 do
      get admin_accounts_path(status: "all")
    end
    assert_equal expected.first(20), css_select("[data-admin-account]").map { _1["data-admin-account"] }
    get admin_accounts_path(status: "all", page: 2)
    assert_equal expected.drop(20), css_select("[data-admin-account]").map { _1["data-admin-account"] }
    [ "invalid", { invalid: "shape" } ].each do |status|
      assert_no_difference "PlatformAdminAccessLog.count" do
        get admin_accounts_path, params: { status: }
      end
      assert_response :bad_request
      assert_no_accounts
    end
  end

  test "journal failure rolls back page and row entries before disclosure" do
    grant_access
    original = PlatformAdminAccessLog.method(:record_access!)
    PlatformAdminAccessLog.define_singleton_method(:record_access!) do |**attributes|
      original.call(**attributes)
      raise ActiveRecord::StatementInvalid, "private error"
    end
    assert_no_difference "PlatformAdminAccessLog.count" do
      get admin_accounts_path
    end
    assert_response :service_unavailable
    assert_not_includes response.body, "private error"
    assert_no_accounts
  ensure
    PlatformAdminAccessLog.define_singleton_method(:record_access!, original) if original
  end

  test "role revocation after resolving scope is rechecked under lock" do
    grant_access
    original = AdminAccountPolicy::Scope.instance_method(:resolve)
    admin = @admin
    AdminAccountPolicy::Scope.define_method(:resolve) do
      original.bind_call(self).tap { admin.update!(platform_admin: false) }
    end
    assert_no_difference "PlatformAdminAccessLog.count" do
      get admin_accounts_path
    end
    assert_response :forbidden
    assert_no_accounts
  ensure
    AdminAccountPolicy::Scope.define_method(:resolve, original) if original
  end

  test "technical logs exclude reasons and account email addresses" do
    output = StringIO.new
    logger = ActiveSupport::TaggedLogging.new(ActiveSupport::Logger.new(output, level: :debug))
    components = [ Rails, ActionController::Base, ActiveRecord::Base ]
    previous_loggers = components.map(&:logger)
    components.each { |component| component.logger = logger }
    post access_admin_accounts_path, params: { access_reason: "Confidential synthetic account reason" }
    get admin_accounts_path
    assert_response :success
    assert_includes response.body, @active.email_address
    assert_includes output.string, "[FILTERED]"
    [ "Confidential synthetic account reason", @active.email_address, @suspended.email_address,
      @closed.email_address ].each { |value| assert_not_includes output.string, value }
  ensure
    components&.zip(previous_loggers)&.each { |component, previous| component.logger = previous }
  end

  private
    def create_user(suffix)
      User.create!(email_address: "private-account-#{suffix}@example.test", password: "password",
        email_verified_at: Time.current)
    end

    def sign_in_admin
      sign_in_as(@admin)
      Current.session.update!(mfa_verified_at: Time.current)
    end

    def grant_access
      post access_admin_accounts_path, params: { access_reason: "Synthetic consultation" }
      assert_redirected_to admin_accounts_path
    end

    def assert_no_accounts
      assert_not_includes response.body, @active.email_address
      assert_not_includes response.body, @suspended.email_address
      assert_not_includes response.body, @closed.email_address
      assert_select "[data-admin-account]", count: 0
    end
end
