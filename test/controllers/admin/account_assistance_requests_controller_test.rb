require "test_helper"

class Admin::AccountAssistanceRequestsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @admin = users(:one)
    @admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Assistance key")
    MfaRecoveryCode.generate_for!(user: @admin)
    PlatformAdminPromotion.call(user: @admin)
    sign_in_admin
    @received = AccountAssistanceRequest.create!(contact_email: "private-received@example.test")
    @closed = AccountAssistanceRequest.create!(contact_email: "private-closed@example.test",
      status: "closed", closed_at: Time.current)
  end

  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "direct access discloses nothing before a dedicated reason is granted" do
    post access_queue_admin_product_reports_path, params: { access_reason: "Other queue" }
    assert_no_difference "PlatformAdminAccessLog.count" do
      get admin_account_assistance_requests_path(status: "all")
    end
    assert_response :success
    assert_select "textarea[name=access_reason][required]"
    assert_select "[data-assistance-request]", count: 0
    assert_private_response
    assert_no_private_content
  end

  test "anonymous ordinary seller collaborator and group administrator cannot open the queue" do
    sign_out
    get admin_account_assistance_requests_path
    assert_redirected_to new_session_path
    post access_admin_account_assistance_requests_path, params: { access_reason: "Synthetic consultation" }
    assert_redirected_to new_session_path

    user = users(:two)
    ordinary = User.create!(email_address: "assistance-ordinary@example.test", password: "password",
      email_verified_at: Time.current)
    owner = User.create!(email_address: "assistance-owner@example.test", password: "password",
      email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: owner, status: "accepted")
    shop = Shop.create!(user: owner, seller_application: application, name: "Synthetic shop")
    ActsAsTenant.with_tenant(shop) do
      membership = ShopStaffMembership.create!(user:, accepted_at: Time.current)
      membership.permissions.create!(permission: "staff", granted_by: owner, granted_at: Time.current)
      group = Group.create!(name: "Synthetic group")
      group.group_memberships.create!(user:, role: "primary", joined_at: Time.current)
      group.update!(status: "active")
    end
    [ ordinary, user, owner ].each do |actor|
      sign_in_as(actor)
      Current.session.update!(mfa_verified_at: Time.current)
      assert_no_difference "PlatformAdminAccessLog.count" do
        get admin_account_assistance_requests_path(status: "all")
        assert_response :forbidden
        assert_no_private_content
        post access_admin_account_assistance_requests_path, params: { access_reason: "Synthetic consultation" }
        assert_response :forbidden
      end
      assert_empty AccountAssistanceRequestPolicy::Scope.new(actor, AccountAssistanceRequest).resolve
      sign_out
    end
  end

  test "MFA and fresh unrevoked administrator sessions are required on both endpoints" do
    Current.session.update!(mfa_verified_at: nil)
    get admin_account_assistance_requests_path
    assert_redirected_to new_session_path
    assert_no_private_content
    sign_in_as(@admin)
    post access_admin_account_assistance_requests_path, params: { access_reason: "Synthetic consultation" }
    assert_redirected_to new_session_path

    sign_in_admin
    grant_access
    Current.session.destroy!
    get admin_account_assistance_requests_path
    assert_redirected_to new_session_path
    assert_no_private_content

    sign_in_admin
    grant_access
    Current.session.update!(last_activity_at: 31.minutes.ago)
    get admin_account_assistance_requests_path
    assert_redirected_to new_session_path
    assert_no_private_content

    sign_in_admin
    @admin.update!(moderation_suspended_at: Time.current)
    get admin_account_assistance_requests_path
    assert_redirected_to new_session_path
    assert_no_private_content
  end

  test "reason is bounded expires after ten minutes and is bound to the current session" do
    [ "", " ", "x" * 501, { invalid: "shape" } ].each do |reason|
      post access_admin_account_assistance_requests_path, params: { access_reason: reason }
      assert_redirected_to admin_account_assistance_requests_path
      get admin_account_assistance_requests_path
      assert_no_private_content
    end
    grant_access
    travel 10.minutes do
      get admin_account_assistance_requests_path
      assert_no_private_content
    end
    grant_access
    sign_in_admin
    get admin_account_assistance_requests_path
    assert_no_private_content
  end

  test "every disclosed row and page are committed to the journal with no content copied" do
    grant_access
    assert_no_enqueued_jobs do
      assert_no_difference "AccountAssistanceRequest.count" do
        assert_difference "PlatformAdminAccessLog.count", 2 do
          get admin_account_assistance_requests_path
        end
      end
    end
    assert_response :success
    assert_includes response.body, @received.contact_email
    assert_not_includes response.body, @closed.contact_email
    logs = PlatformAdminAccessLog.order(:id).last(2)
    assert_equal %w[AccountAssistanceRequestPage AccountAssistanceRequest], logs.map(&:subject_type)
    assert_equal [ "index", @received.id.to_s ], logs.map(&:subject_id)
    assert logs.all? { |log| log.actor == @admin && log.reason == "Synthetic consultation" }
    assert_not_includes logs.map(&:attributes).to_s, @received.contact_email
    assert_select "a[href^='mailto:']", count: 0
    assert_select "form[action=?]", access_admin_account_assistance_requests_path, count: 0
    assert_select "[data-turbo-method]", count: 0
    assert_private_response
  end

  test "filters are allowlisted and only matching rows are disclosed and journaled" do
    grant_access
    get admin_account_assistance_requests_path(status: "closed")
    assert_response :success
    assert_includes response.body, @closed.contact_email
    assert_not_includes response.body, @received.contact_email
    assert_equal @closed.id.to_s, PlatformAdminAccessLog.order(:id).last.subject_id
    get admin_account_assistance_requests_path(status: "all")
    assert_includes response.body, @closed.contact_email
    assert_includes response.body, @received.contact_email
    [ "invalid", "received' OR 1=1", { invalid: "shape" } ].each do |status|
      assert_no_difference "PlatformAdminAccessLog.count" do
        get admin_account_assistance_requests_path, params: { status: }
      end
      assert_response :bad_request
      assert_no_private_content
    end
  end

  test "pagination keeps the filter and audits exactly the displayed page in deterministic order" do
    21.times do |index|
      AccountAssistanceRequest.create!(contact_email: "page-#{index}@example.test",
        status: "closed", closed_at: Time.current, created_at: @closed.created_at)
    end
    expected = AccountAssistanceRequest.where(status: "closed").order(created_at: :desc, id: :desc).pluck(:id)
    grant_access
    assert_difference "PlatformAdminAccessLog.count", 21 do
      get admin_account_assistance_requests_path(status: "closed")
    end
    assert_select "[data-assistance-request]", count: 20
    assert_equal expected.first(20).map(&:to_s), css_select("[data-assistance-request]").map { |node| node["data-assistance-request"] }
    assert_select "nav[aria-label=?] a[href*='status=closed']", I18n.t("pagination.label")
    assert_difference "PlatformAdminAccessLog.count", 3 do
      get admin_account_assistance_requests_path(status: "closed", page: 2)
    end
    assert_equal expected.drop(20).map(&:to_s), css_select("[data-assistance-request]").map { |node| node["data-assistance-request"] }
    assert_not_includes response.body, @received.contact_email
  end

  test "page or row journal failure prevents all disclosure and rolls back partial auditing" do
    grant_access
    original_page = PlatformAdminAccessLog.method(:create!)
    original_rows = PlatformAdminAccessLog.method(:record_access!)
    PlatformAdminAccessLog.define_singleton_method(:create!) { |**| raise ActiveRecord::StatementInvalid, "private journal details" }
    assert_no_difference "PlatformAdminAccessLog.count" do
      get admin_account_assistance_requests_path
    end
    assert_response :service_unavailable
    assert_no_private_content
    assert_not_includes response.body, "private journal details"
    PlatformAdminAccessLog.define_singleton_method(:create!, original_page)
    PlatformAdminAccessLog.define_singleton_method(:record_access!) do |**attributes|
      original_rows.call(**attributes)
      raise ActiveRecord::StatementInvalid, "private row details"
    end
    assert_no_difference "PlatformAdminAccessLog.count" do
      get admin_account_assistance_requests_path
    end
    assert_response :service_unavailable
    assert_no_private_content
    assert_includes response.headers["Cache-Control"], "no-store"
  ensure
    PlatformAdminAccessLog.define_singleton_method(:create!, original_page) if original_page
    PlatformAdminAccessLog.define_singleton_method(:record_access!, original_rows) if original_rows
  end

  test "empty page is audited and administrative role revocation removes access" do
    @received.delete
    grant_access
    assert_difference "PlatformAdminAccessLog.count", 1 do
      get admin_account_assistance_requests_path
    end
    assert_response :success
    assert_select "[role=status]", text: I18n.t("admin_assistance.empty")
    @admin.update!(platform_admin: false)
    assert_no_difference "PlatformAdminAccessLog.count" do
      get admin_account_assistance_requests_path
    end
    assert_response :forbidden
    assert_no_private_content
  end

  test "dashboard links to the queue without exposing requests or granting consultation" do
    assert_no_difference "PlatformAdminAccessLog.count" do
      get admin_dashboard_path
    end
    assert_select "a[href=?]", admin_account_assistance_requests_path
    assert_nil session[:account_assistance_access]
    assert_no_private_content
  end

  test "technical logs contain neither contact addresses nor the submitted consultation reason" do
    output = StringIO.new
    logger = ActiveSupport::TaggedLogging.new(ActiveSupport::Logger.new(output, level: :debug))
    components = [ Rails, ActionController::Base, ActiveRecord::Base ]
    previous_loggers = components.map(&:logger)
    components.each { |component| component.logger = logger }
    reason = "Synthetic confidential assistance purpose"

    post access_admin_account_assistance_requests_path, params: { access_reason: reason }
    get admin_account_assistance_requests_path(status: "all")

    assert_response :success
    assert_includes response.body, @received.contact_email
    assert_includes output.string, "[FILTERED]"
    assert_not_includes output.string, @received.contact_email
    assert_not_includes output.string, @closed.contact_email
    assert_not_includes output.string, reason
  ensure
    components&.zip(previous_loggers)&.each { |component, previous| component.logger = previous }
  end

  private
    def sign_in_admin
      sign_in_as(@admin)
      Current.session.update!(mfa_verified_at: Time.current)
    end

    def grant_access
      post access_admin_account_assistance_requests_path, params: { access_reason: "Synthetic consultation" }
      assert_redirected_to admin_account_assistance_requests_path
    end

    def assert_no_private_content
      assert_not_includes response.body, @received.contact_email
      assert_not_includes response.body, @closed.contact_email
      assert_select "[data-assistance-request]", count: 0
    end

    def assert_private_response
      assert_includes response.headers["Cache-Control"], "private"
      assert_includes response.headers["Cache-Control"], "no-store"
      assert_equal "no-referrer", response.headers["Referrer-Policy"]
      assert_select "meta[name=turbo-cache-control][content=no-cache]"
    end
end
