require "test_helper"

class Admin::DashboardsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @admin = users(:one)
    @admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Dashboard key")
    MfaRecoveryCode.generate_for!(user: @admin)
    PlatformAdminPromotion.call(user: @admin)
    sign_in_as(@admin)
    Current.session.update!(mfa_verified_at: Time.current)
    @created_users = []
  end

  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "requires a platform administrator with a current MFA session" do
    get admin_dashboard_path
    assert_response :success
    assert_select "[data-dashboard-section=suspended_products]"
    assert_select "[data-dashboard-section=active_categories]"

    sign_out
    ordinary_user = create_user
    sign_in_as(ordinary_user)
    Current.session.update!(mfa_verified_at: Time.current)
    get admin_dashboard_path
    assert_response :forbidden
    assert_select "[data-dashboard-section=suspended_products]", count: 0
    assert_select "[data-dashboard-section=active_categories]", count: 0

    sign_in_as(@admin)
    get admin_dashboard_path
    assert_redirected_to new_session_path
    assert_select "[data-dashboard-section=suspended_products]", count: 0
    assert_select "[data-dashboard-section=active_categories]", count: 0

    sign_in_as(@admin)
    Current.session.update!(mfa_verified_at: Time.current, last_activity_at: 31.minutes.ago)
    get admin_dashboard_path
    assert_redirected_to new_session_path
  end

  test "only pages with admin navigation disable Turbo restoration" do
    get root_path
    assert_response :success
    assert_select "nav a[href=?]", admin_dashboard_path
    assert_select "meta[name=turbo-cache-control][content=no-cache]"
    assert_select "body[data-controller=shop-context]"

    sign_out
    get root_path
    assert_response :success
    assert_select "nav a[href=?]", admin_dashboard_path, count: 0
    assert_select "meta[name=turbo-cache-control][content=no-cache]", count: 0
    assert_select "body[data-controller=shop-context]", count: 0

    sign_in_as(create_user)
    get root_path
    assert_response :success
    assert_select "nav a[href=?]", admin_dashboard_path, count: 0
    assert_select "meta[name=turbo-cache-control][content=no-cache]", count: 0
    assert_select "body[data-controller=shop-context]", count: 0
  end

  test "shows only aggregate counts for validated states and links to existing queues" do
    base_application_counts = SellerApplication.where(status: %w[under_review changes_requested]).group(:status).count
    base_open_shops = Shop.where(closed_at: nil).count
    base_closed_shops = Shop.where.not(closed_at: nil).count
    base_accounts = account_counts
    base_product_reports, base_reviews = ActsAsTenant.without_tenant do
      [
        ProductReport.where(closed_at: nil).count,
        ProductModerationReview.where(status: %w[received in_review waiting_for_information]).group(:status).count
      ]
    end
    base_message_reports = MessageReport.where(status: "open").count

    active_account = create_user
    suspended_account = create_user
    suspended_account.update!(moderation_suspended_at: Time.current)
    closed_account = create_user
    closed_account.update!(account_closed_at: Time.current)
    closed_account.update!(moderation_suspended_at: Time.current)

    SellerApplication.create!(user: create_user, status: "under_review")
    SellerApplication.create!(user: create_user, status: "changes_requested")
    seller, open_shop = create_shop("open")
    _closed_seller, closed_shop = create_shop("closed", closed: true)

    ActsAsTenant.with_tenant(open_shop) do
      product = Product.create!(name: "PRIVATE product name", published: true)
      ProductReport.create!(product:, category: "third_party_rights", reason: "PRIVATE report reason")
      ProductReport.create!(product:, category: "third_party_rights", reason: "Closed report",
        closed_at: Time.current)
    end
    create_review(open_shop, seller, "received")
    create_review(open_shop, seller, "waiting_for_information")
    create_message_reports

    sign_in_as(@admin)
    Current.session.update!(mfa_verified_at: Time.current)
    ActsAsTenant.current_tenant = closed_shop
    assert_no_difference "PlatformAdminAccessLog.count" do
      get admin_dashboard_path
    end

    assert_same closed_shop, ActsAsTenant.current_tenant
    ActsAsTenant.current_tenant = nil
    assert_response :success
    assert_includes response.headers["Cache-Control"], "private"
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_select "meta[name=turbo-cache-control][content=no-cache]"
    assert_select "main section form", count: 0
    assert_select "main nav[aria-label=?]", I18n.t("platform_dashboard.navigation") do
      assert_select "a[href=?][aria-current=page]", admin_dashboard_path
      [ admin_seller_applications_path, admin_shops_path, admin_accounts_path, admin_product_reports_path,
        admin_moderation_reviews_path, admin_communication_moderation_events_path, admin_communication_deliveries_path,
        admin_product_categories_path, admin_orders_path, admin_fulfillment_points_path, buyer_dashboard_path ].each do |path|
        assert_select "a[href=?]", path
      end
    end
    assert_select "[data-dashboard-section=orders]", count: 0
    assert_select "[data-dashboard-section=conversations]", count: 0
    assert_nil session[:moderation_admin_access]
    assert_nil session[:seller_application_queue_access]
    assert_nil session[:admin_shop_access]

    assert_select "[data-dashboard-section=seller_applications]" do
      assert_select "a[href=?]", admin_seller_applications_path
      assert_includes response.body, I18n.t("platform_dashboard.seller_applications.under_review",
        count: base_application_counts.fetch("under_review", 0) + 1)
      assert_includes response.body, I18n.t("platform_dashboard.seller_applications.changes_requested",
        count: base_application_counts.fetch("changes_requested", 0) + 1)
    end
    assert_select "[data-dashboard-section=shops]" do
      assert_select "a[href=?]", admin_shops_path
      assert_includes response.body, I18n.t("platform_dashboard.shops.open", count: base_open_shops + 1)
      assert_includes response.body, I18n.t("platform_dashboard.shops.closed", count: base_closed_shops + 1)
    end
    assert_select "[data-dashboard-section=accounts]" do
      assert_includes response.body, I18n.t("platform_dashboard.accounts.active",
        count: base_accounts.fetch("active", 0) + @created_users.count { _1.active? })
      assert_includes response.body, I18n.t("platform_dashboard.accounts.suspended",
        count: base_accounts.fetch("suspended", 0) + 1)
      assert_includes response.body, I18n.t("platform_dashboard.accounts.closed",
        count: base_accounts.fetch("closed", 0) + 1)
    end
    assert_select "[data-dashboard-section=product_reports]" do
      assert_includes response.body, I18n.t("platform_dashboard.product_reports.open", count: base_product_reports + 1)
      assert_select "a[href=?]", admin_product_reports_path
    end
    assert_select "[data-dashboard-section=moderation_reviews]" do
      assert_includes response.body, I18n.t("platform_dashboard.moderation_reviews.to_review",
        count: base_reviews.fetch("received", 0) + base_reviews.fetch("in_review", 0) + 1)
      assert_includes response.body, I18n.t("platform_dashboard.moderation_reviews.waiting_for_information",
        count: base_reviews.fetch("waiting_for_information", 0) + 1)
      assert_select "a[href=?]", admin_moderation_reviews_path
    end
    assert_select "[data-dashboard-section=message_reports]" do
      assert_includes response.body, I18n.t("platform_dashboard.message_reports.open", count: base_message_reports + 1)
      assert_select "a[href=?]", admin_communication_moderation_events_path
    end
    assert_select "[data-dashboard-section=delivery_reconciliation] a[href=?]", admin_communication_deliveries_path

    dashboard_content = css_select("main section").first.to_html
    [ active_account, suspended_account, closed_account, seller, open_shop, closed_shop,
      *@created_users ].each do |record|
      assert_not_includes dashboard_content, record.email_address if record.respond_to?(:email_address)
      assert_not_includes dashboard_content, record.name if record.respond_to?(:name)
    end
    assert_not_includes dashboard_content, "PRIVATE product name"
    assert_not_includes dashboard_content, "PRIVATE report reason"
    assert_not_includes dashboard_content, "PRIVATE review product"
    assert_not_includes dashboard_content, "PRIVATE event reason"
    assert_not_includes dashboard_content, "PRIVATE review statement"
    assert_not_includes dashboard_content, "PRIVATE conversation subject"
    assert_not_includes dashboard_content, "PRIVATE message body"
    assert_not_includes dashboard_content, "PRIVATE message report"
  end

  test "navigation exposes the dashboard only to platform administrators" do
    get root_path
    assert_select "nav a[href=?]", admin_dashboard_path, count: 1

    sign_out
    sign_in_as(create_user)
    get root_path
    assert_select "nav a[href=?]", admin_dashboard_path, count: 0
  end

  test "suspended products and unarchived categories count globally without details" do
    get admin_dashboard_path
    assert_response :success
    assert_select "[data-dashboard-section=suspended_products] p", text: "0 produit suspendu"
    assert_select "[data-dashboard-section=active_categories] p", text: "0 catégorie non archivée"

    _, open_shop = create_shop("counter-open")
    _, closed_shop = create_shop("counter-closed", closed: true)
    ActsAsTenant.with_tenant(open_shop) do
      Product.create!(name: "PRIVATE suspended open", moderation_status: "suspended")
      Product.create!(name: "PRIVATE correction", moderation_status: "correction_requested")
      Product.create!(name: "PRIVATE normal", moderation_status: "none")
    end
    closed_product = ActsAsTenant.with_tenant(closed_shop) do
      Product.create!(name: "PRIVATE suspended closed", moderation_status: "suspended")
    end
    ActsAsTenant.with_tenant(closed_shop) { Product.create!(name: "PRIVATE closed normal", moderation_status: "none") }
    ProductCategory.create!(name: "PRIVATE category active")
    ProductCategory.create!(name: "PRIVATE category archived", archived_at: Time.current)
    ActsAsTenant.current_tenant = open_shop

    get admin_dashboard_path
    assert_response :success
    assert_same open_shop, ActsAsTenant.current_tenant
    assert_select "[data-dashboard-section=suspended_products] p", text: "2 produits suspendus"
    assert_select "[data-dashboard-section=active_categories] p", text: "1 catégorie non archivée"
    assert_select "[data-dashboard-section=suspended_products] p", count: 1
    assert_select "[data-dashboard-section=active_categories] p", count: 1
    assert_includes response.headers["Cache-Control"], "private"
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_select "meta[name=turbo-cache-control][content=no-cache]"
    assert_no_match(/PRIVATE suspended|PRIVATE correction|PRIVATE normal|PRIVATE closed|PRIVATE category|PRIVATE shop/, response.body)
    assert_not_includes response.body, "PRIVATE event reason"
    assert_nil session[:moderation_admin_access]

    ActsAsTenant.with_tenant(closed_shop) { closed_product.update!(moderation_status: "none") }
    ProductCategory.create!(name: "PRIVATE second category")
    get admin_dashboard_path
    assert_response :success
    assert_select "[data-dashboard-section=suspended_products] p", text: "1 produit suspendu"
    assert_select "[data-dashboard-section=active_categories] p", text: "2 catégories non archivées"
  end

  test "new aggregates are inaccessible after session revocation" do
    get admin_dashboard_path
    assert_response :success
    Current.session.destroy!
    get admin_dashboard_path
    assert_redirected_to new_session_path
    assert_select "[data-dashboard-section=suspended_products]", count: 0
    assert_select "[data-dashboard-section=active_categories]", count: 0
    assert_no_match(/produits? suspendus?|catégories? non archivées?/, response.body)
  end

  test "overdue decision count follows Paris dates and pending states across shops" do
    travel_to Time.utc(2026, 3, 28, 22, 59, 59) do
      sign_in_as(@admin)
      Current.session.update!(mfa_verified_at: Time.current)
      get admin_dashboard_path
      assert_response :success
      assert_select "[data-dashboard-section=moderation_reviews] p", text: "0 examen en retard"

      seller, shop = create_shop("overdue-one")
      other_seller, other_shop = create_shop("overdue-two", closed: true)
      reviews = [
        create_review(shop, seller, "received", decision_due_on: Date.new(2026, 3, 27)),
        create_review(other_shop, other_seller, "in_review", decision_due_on: Date.new(2026, 3, 27)),
        create_review(shop, seller, "waiting_for_information", decision_due_on: Date.new(2026, 3, 27)),
        create_review(shop, seller, "decided", decision_due_on: Date.new(2026, 3, 27)),
        create_review(shop, seller, "superseded", decision_due_on: Date.new(2026, 3, 27)),
        create_review(shop, seller, "received", decision_due_on: Date.new(2026, 3, 28)),
        create_review(shop, seller, "in_review", decision_due_on: Date.new(2026, 3, 29))
      ]

      ActsAsTenant.current_tenant = shop
      get admin_dashboard_path
      assert_response :success
      assert_same shop, ActsAsTenant.current_tenant
      assert_select "[data-dashboard-section=moderation_reviews] p", text: "2 examens en retard"
      assert_equal [ true, true, false, false, false, false, false ], reviews.map(&:decision_overdue?)
      assert_includes response.headers["Cache-Control"], "no-store"
      assert_no_match(/PRIVATE review product|PRIVATE review statement|PRIVATE event reason/, response.body)
      reviews.each { assert_not_includes response.body, _1.reference }

      travel 1.second
      get admin_dashboard_path
      assert_response :success
      assert_select "[data-dashboard-section=moderation_reviews] p", text: "3 examens en retard"
      assert_equal [ true, true, false, false, false, true, false ], reviews.map(&:decision_overdue?)
    end
  end

  test "overdue count is inaccessible after administrator session revocation" do
    seller, shop = create_shop("revoked")
    create_review(shop, seller, "received", decision_due_on: Date.current - 2)
    get admin_dashboard_path
    assert_response :success
    assert_select "[data-dashboard-section=moderation_reviews] p", text: "1 examen en retard"

    Current.session.destroy!
    get admin_dashboard_path
    assert_redirected_to new_session_path
    assert_no_match(/examen en retard/, response.body)
  end

  private
    def account_counts
      {
        "active" => User.where(account_closed_at: nil, moderation_suspended_at: nil).count,
        "suspended" => User.where(account_closed_at: nil).where.not(moderation_suspended_at: nil).count,
        "closed" => User.where.not(account_closed_at: nil).count
      }
    end

    def create_user
      User.create!(email_address: "platform-dashboard-#{SecureRandom.hex(6)}@example.com",
        password: "password", email_verified_at: Time.current).tap { @created_users << _1 }
    end

    def create_shop(key, closed: false)
      seller = create_user
      application = SellerApplication.create!(user: seller, status: "accepted")
      seller.update!(seller: true)
      shop = Shop.create!(user: seller, seller_application: application, name: "PRIVATE shop #{key}")
      shop.update!(closed_at: Time.current) if closed
      [ seller, shop ]
    end

    def create_review(shop, seller, status, decision_due_on: 5.days.from_now.to_date)
      ActsAsTenant.with_tenant(shop) do
        product = Product.create!(name: "PRIVATE review product #{status}")
        event = ProductModerationEvent.create!(product:, actor: @admin, measure: "suspended",
          category: "third_party_rights", reason: "PRIVATE event reason", corrections: "PRIVATE corrections")
        ProductModerationReview.create!(product:, seller:, product_moderation_event: event, reference: SecureRandom.uuid,
          status:, statement: "PRIVATE review statement", acknowledgement_due_on: 2.days.from_now.to_date,
          decision_due_on:,
          information_requested_at: (Time.current if status == "waiting_for_information"))
      end
    end

    def create_message_reports
      author = create_user
      recipient = create_user
      Current.reset
      Current.session = author.sessions.create!
      conversation = ConversationWorkflow.create!(actor: author, scope_kind: "direct",
        subject: "PRIVATE conversation subject", recipient:)
      message = MessageWorkflow.publish!(actor: author, conversation:, body: "PRIVATE message body",
        idempotency_key: SecureRandom.uuid)
      MessageReport.create!(message:, reported_by: recipient, reason: "Closed private complaint",
        status: "dismissed", closed_at: Time.current)
      MessageReport.create!(message:, reported_by: recipient, reason: "PRIVATE message report")
    end
end
