require "test_helper"

class Admin::ShopsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @admin = users(:one)
    @admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Shops key")
    MfaRecoveryCode.generate_for!(user: @admin)
    PlatformAdminPromotion.call(user: @admin)
    sign_in_admin
    @open = create_shop("PRIVATE open shop")
    @closed = create_shop("PRIVATE closed shop", closed: true)
  end

  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "direct access and reasons for other queues never disclose shops or create audit entries" do
    post access_admin_account_assistance_requests_path, params: { access_reason: "Other consultation" }
    without_business_effects do
      assert_no_difference "PlatformAdminAccessLog.count" do
        get admin_shops_path(status: "all")
      end
    end
    assert_response :success
    assert_select "textarea[name=access_reason][required][maxlength='500']"
    assert_no_shops
    assert_private_response
  end

  test "anonymous ordinary seller collaborator and group administrator cannot consult or grant access" do
    sign_out
    [ :get, :post ].each do |method|
      public_send(method, method == :get ? admin_shops_path : access_admin_shops_path)
      assert_redirected_to new_session_path
      assert_no_shops
    end

    ordinary = User.create!(email_address: "shops-ordinary@example.test", password: "password",
      email_verified_at: Time.current)
    staff = users(:two)
    ActsAsTenant.with_tenant(@open) do
      membership = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      membership.permissions.create!(permission: "staff", granted_by: @open.user, granted_at: Time.current)
      Group.create!(name: "Synthetic group").tap do |group|
        group.group_memberships.create!(user: staff, role: "primary", joined_at: Time.current)
        group.update!(status: "active")
      end
    end
    [ ordinary, @open.user, staff ].each do |actor|
      sign_in_as(actor)
      Current.session.update!(mfa_verified_at: Time.current)
      without_business_effects do
        assert_no_difference "PlatformAdminAccessLog.count" do
          get admin_shops_path(status: "all")
          assert_response :forbidden
          assert_no_shops
          post access_admin_shops_path, params: { access_reason: "Synthetic consultation" }
          assert_response :forbidden
        end
      end
      assert_empty AdminShopPolicy::Scope.new(actor, Shop).resolve
      sign_out
    end
  end

  test "both endpoints require MFA and an unrevoked unexpired administrator session" do
    [ :missing_mfa, :revoked, :idle, :old, :suspended, :closed ].each do |state|
      [ :get, :post ].each do |method|
        @admin.update!(moderation_suspended_at: nil, account_closed_at: nil)
        sign_in_admin
        grant_access
        case state
        when :missing_mfa then Current.session.update!(mfa_verified_at: nil)
        when :revoked then Current.session.destroy!
        when :idle then Current.session.update!(last_activity_at: 31.minutes.ago)
        when :old then Current.session.update!(created_at: 13.hours.ago)
        when :suspended then @admin.update!(moderation_suspended_at: Time.current)
        when :closed then @admin.update!(account_closed_at: Time.current)
        end
        without_business_effects do
          assert_no_difference "PlatformAdminAccessLog.count" do
            public_send(method, method == :get ? admin_shops_path : access_admin_shops_path,
              params: { access_reason: "Synthetic consultation" })
          end
        end
        assert_redirected_to new_session_path
        assert_no_shops
        assert_includes response.headers["Cache-Control"], "no-store"
      end
    end
  end

  test "dedicated reason is bounded expires at ten minutes and cannot cross sessions" do
    [ "", " ", "x" * 501, { invalid: "shape" } ].each do |reason|
      grant_access
      assert_no_difference "PlatformAdminAccessLog.count" do
        post access_admin_shops_path, params: { access_reason: reason }
        assert_redirected_to admin_shops_path
        get admin_shops_path
      end
      assert_no_shops
    end
    grant_access
    travel 10.minutes do
      assert_no_difference "PlatformAdminAccessLog.count" do
        get admin_shops_path
      end
      assert_no_shops
    end
    grant_access
    sign_in_admin
    get admin_shops_path
    assert_no_shops
  end

  test "consultation audits each displayed shop and page without copying names or personal fields" do
    grant_access
    ActsAsTenant.current_tenant = @closed
    without_business_effects do
      assert_difference "PlatformAdminAccessLog.count", 3 do
        get admin_shops_path(status: "all")
      end
    end
    assert_same @closed, ActsAsTenant.current_tenant
    assert_response :success
    assert_includes response.body, @open.name
    assert_includes response.body, @closed.name
    assert_includes response.body, I18n.l(@closed.closed_at, format: :short)
    assert_select "[data-admin-shop]", count: 2
    assert_select "main section form[method=post]", count: 0
    assert_select "main section a", count: 1
    logs = PlatformAdminAccessLog.order(:id).last(3)
    assert_equal %w[ShopPage Shop Shop], logs.map(&:subject_type)
    assert_equal [ "index", @closed.id.to_s, @open.id.to_s ], logs.map(&:subject_id)
    assert logs.all? { |log| log.actor == @admin && log.reason == "Synthetic consultation" }
    [ @open, @closed ].each do |shop|
      [ shop.name, shop.contact_email, shop.description, shop.user.email_address ].each do |value|
        assert_not_includes logs.map(&:attributes).to_s, value
      end
    end
    assert_no_personal_content
    assert_private_response
  end

  test "filters are allowlisted and closure is reflected on the next consultation" do
    grant_access
    get admin_shops_path
    assert_includes response.body, @open.name
    assert_not_includes response.body, @closed.name
    get admin_shops_path(status: "closed")
    assert_not_includes response.body, @open.name
    assert_includes response.body, @closed.name
    assert_equal @closed.id.to_s, PlatformAdminAccessLog.order(:id).last.subject_id

    @open.update!(closed_at: Time.current)
    get admin_shops_path
    assert_no_shops
    assert_select "[role=status]", text: I18n.t("admin_shops.empty")
    get admin_shops_path(status: "closed")
    assert_includes response.body, @open.name
    [ "invalid", "open' OR 1=1", { invalid: "shape" } ].each do |status|
      without_business_effects do
        assert_no_difference "PlatformAdminAccessLog.count" do
          get admin_shops_path, params: { status: }
        end
      end
      assert_response :bad_request
      assert_no_shops
    end
  end

  test "pagination retains the filter and audits exactly the displayed page in stable order" do
    21.times { |index| create_shop("Page shop #{index}", closed: true, created_at: @closed.created_at) }
    expected = Shop.where.not(closed_at: nil).order(created_at: :desc, id: :desc).pluck(:id).map(&:to_s)
    grant_access
    assert_difference "PlatformAdminAccessLog.count", 21 do
      get admin_shops_path(status: "closed")
    end
    assert_equal expected.first(20), css_select("[data-admin-shop]").map { |node| node["data-admin-shop"] }
    assert_select "nav[aria-label=?] a[href*='status=closed']", I18n.t("pagination.label")
    assert_difference "PlatformAdminAccessLog.count", 3 do
      get admin_shops_path(status: "closed", page: 2)
    end
    assert_equal expected.drop(20), css_select("[data-admin-shop]").map { |node| node["data-admin-shop"] }
    assert_equal expected.drop(20), PlatformAdminAccessLog.order(:id).last(2).map(&:subject_id)
    assert_not_includes response.body, @open.name
  end

  test "failure on the page or a later row rolls back all auditing and discloses nothing" do
    grant_access
    original_page = PlatformAdminAccessLog.method(:create!)
    original_rows = PlatformAdminAccessLog.method(:record_access!)
    PlatformAdminAccessLog.define_singleton_method(:create!) { |**| raise ActiveRecord::StatementInvalid, "private journal details" }
    assert_audit_failure
    PlatformAdminAccessLog.define_singleton_method(:create!, original_page)
    row_count = 0
    PlatformAdminAccessLog.define_singleton_method(:record_access!) do |**attributes|
      original_rows.call(**attributes)
      row_count += 1
      raise ActiveRecord::RecordInvalid if row_count == 2
    end
    assert_audit_failure
    assert_equal 2, row_count
  ensure
    PlatformAdminAccessLog.define_singleton_method(:create!, original_page) if original_page
    PlatformAdminAccessLog.define_singleton_method(:record_access!, original_rows) if original_rows
  end

  test "role revocation after granting a reason denies both endpoints" do
    grant_access
    @admin.update!(platform_admin: false)
    without_business_effects do
      assert_no_difference "PlatformAdminAccessLog.count" do
        get admin_shops_path
        assert_response :forbidden
        assert_no_shops
        post access_admin_shops_path, params: { access_reason: "Synthetic consultation" }
        assert_response :forbidden
      end
    end
  end

  test "locked authorization rechecks a revocation after the policy scope was resolved" do
    grant_access
    original_scope = AdminShopPolicy::Scope.instance_method(:resolve)
    admin = @admin
    AdminShopPolicy::Scope.define_method(:resolve) do
      original_scope.bind_call(self).tap { admin.update!(platform_admin: false) }
    end
    assert_no_difference "PlatformAdminAccessLog.count" do
      get admin_shops_path(status: "all")
    end
    assert_response :forbidden
    assert_no_shops
    assert_not @admin.reload.platform_admin?
  ensure
    AdminShopPolicy::Scope.define_method(:resolve, original_scope) if original_scope
  end

  test "an empty page is journaled even when no shops match" do
    @open.update!(closed_at: Time.current)
    grant_access
    assert_difference "PlatformAdminAccessLog.count", 1 do
      get admin_shops_path
    end
    assert_response :success
    assert_no_shops
    assert_select "[role=status]", text: I18n.t("admin_shops.empty")
    assert_equal "ShopPage", PlatformAdminAccessLog.order(:id).last.subject_type
  end

  test "technical logs exclude consultation reason names and private shop fields" do
    output = StringIO.new
    logger = ActiveSupport::TaggedLogging.new(ActiveSupport::Logger.new(output, level: :debug))
    components = [ Rails, ActionController::Base, ActiveRecord::Base ]
    previous_loggers = components.map(&:logger)
    components.each { |component| component.logger = logger }
    post access_admin_shops_path, params: { access_reason: "Confidential synthetic shop consultation" }
    get admin_shops_path(status: "all")
    assert_response :success
    assert_includes response.body, @open.name
    assert_includes output.string, "[FILTERED]"
    assert_not_includes output.string, "Confidential synthetic shop consultation"
    [ @open, @closed ].each do |shop|
      [ shop.name, shop.contact_email, shop.description, shop.address_line_1, shop.user.email_address ].each do |value|
        assert_not_includes output.string, value
      end
    end
    assert_no_personal_content
  ensure
    components&.zip(previous_loggers)&.each { |component, previous| component.logger = previous }
  end

  test "shop names are escaped rather than interpreted as markup" do
    @open.update!(name: "<script>alert('synthetic')</script>")
    grant_access
    get admin_shops_path
    assert_response :success
    assert_includes response.body, ERB::Util.html_escape(@open.name)
    assert_select "[data-admin-shop] script", count: 0
  end

  private
    def create_shop(name, closed: false, created_at: Time.current)
      owner = User.create!(email_address: "owner-#{SecureRandom.hex(6)}@example.test", password: "password",
        email_verified_at: Time.current, seller: true)
      application = SellerApplication.create!(user: owner, status: "accepted")
      Shop.create!(user: owner, seller_application: application, name:, created_at:,
        closed_at: closed ? Time.current : nil, contact_email: "private-shop@example.test",
        contact_phone: "0102030405", address_line_1: "PRIVATE street", description: "PRIVATE description")
    end

    def sign_in_admin
      sign_in_as(@admin)
      Current.session.update!(mfa_verified_at: Time.current)
    end

    def grant_access
      post access_admin_shops_path, params: { access_reason: "Synthetic consultation" }
      assert_redirected_to admin_shops_path
    end

    def without_business_effects(&block)
      snapshot = -> { [ Shop, User, SellerApplication ].map { |model| model.order(:id).map(&:attributes) } }
      assert_no_changes snapshot do
        assert_no_difference "ActionMailer::Base.deliveries.size" do
          assert_no_enqueued_jobs(&block)
        end
      end
    end

    def assert_audit_failure
      without_business_effects do
        assert_no_difference "PlatformAdminAccessLog.count" do
          get admin_shops_path(status: "all")
        end
      end
      assert_response :service_unavailable
      assert_no_shops
      assert_not_includes response.body, "private journal details"
      assert_includes response.headers["Cache-Control"], "no-store"
    end

    def assert_no_shops
      assert_not_includes response.body, @open.name
      assert_not_includes response.body, @closed.name
      assert_select "[data-admin-shop]", count: 0
      assert_no_personal_content
    end

    def assert_no_personal_content
      content = css_select("main").first&.to_html || response.body
      [ @open, @closed ].each do |shop|
        [ shop.contact_email, shop.contact_phone, shop.description, shop.address_line_1, shop.user.email_address ].each do |value|
          assert_not_includes content, value
        end
      end
    end

    def assert_private_response
      assert_includes response.headers["Cache-Control"], "private"
      assert_includes response.headers["Cache-Control"], "no-store"
      assert_equal "no-referrer", response.headers["Referrer-Policy"]
      assert_select "meta[name=turbo-cache-control][content=no-cache]"
    end
end
