require "test_helper"

class Admin::ProductCategoriesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @previous_setting = Rails.configuration.x.product_category_management_enabled
    Rails.configuration.x.product_category_management_enabled = true
    @admin = users(:one)
    @admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Clé")
    MfaRecoveryCode.generate_for!(user: @admin)
    PlatformAdminPromotion.call(user: @admin)
    sign_in_as(@admin)
    Current.session.update!(mfa_verified_at: Time.current)
  end

  teardown do
    Rails.configuration.x.product_category_management_enabled = @previous_setting
    Current.reset
  end

  test "create rename and archive create immutable events with stable category id" do
    post admin_product_categories_path, params: { product_category: { name: "  Fruits  ", reason: "Création" } }
    assert_redirected_to admin_product_categories_path
    category = ProductCategory.find_by!(name: "Fruits")
    patch admin_product_category_path(category), params: { product_category: { name: "Fruits de saison", reason: "Précision" } }
    assert_redirected_to admin_product_categories_path
    post admin_product_category_archival_path(category), params: { archival: { reason: "Fin de gamme" } }
    assert_redirected_to admin_product_categories_path
    assert category.reload.archived_at?
    events = ProductCategoryEvent.where(product_category: category).order(:id).to_a
    assert_equal %w[created renamed archived], events.map(&:action)
    assert_equal [ [ nil, "Fruits" ], [ "Fruits", "Fruits de saison" ], [ "Fruits de saison", nil ] ],
      events.map { [ _1.previous_name, _1.new_name ] }
    assert_equal [ @admin.id ], events.map(&:actor_id).uniq
    assert_raises(ActiveRecord::RecordNotSaved) { events.first.update!(reason: "Modifié") }
    assert_raises(ActiveRecord::RecordNotDestroyed) { events.first.destroy! }
  end

  test "closed feature permits listing but rejects all mutations and journal access" do
    category = ProductCategory.create!(name: "Fruits")
    Rails.configuration.x.product_category_management_enabled = false
    get admin_product_categories_path
    assert_response :success
    assert_select "form[action='#{admin_product_categories_path}']", count: 0
    assert_no_changes -> { [ category.reload.attributes, ProductCategory.count, ProductCategoryEvent.count ] } do
      assert_raises(Pundit::NotAuthorizedError) do
        ProductCategoryManagement.archive!(actor: @admin, category:, reason: "Motif")
      end
      post admin_product_categories_path, params: { product_category: { name: "Autre", reason: "Motif" } }
      assert_response :forbidden
      patch admin_product_category_path(category), params: { product_category: { name: "Autre", reason: "Motif" } }
      assert_response :forbidden
      post admin_product_category_archival_path(category), params: { archival: { reason: "Motif" } }
      assert_response :forbidden
      get admin_product_category_events_path
      assert_response :forbidden
      post access_admin_product_category_events_path, params: { access_reason: "Audit" }
      assert_response :forbidden
    end
  end

  test "database rejects malformed journal snapshots" do
    category = ProductCategory.create!(name: "Fruits")
    values = { product_category_id: category.id, actor_id: @admin.id, action: "renamed", reason: "Motif",
      previous_name: "Fruits", new_name: nil, created_at: Time.current }
    assert_no_difference "ProductCategoryEvent.count" do
      assert_raises(ActiveRecord::StatementInvalid) do
        ProductCategoryEvent.transaction(requires_new: true) { ProductCategoryEvent.insert_all!([ values ]) }
      end
    end
  end

  test "invalid reasons duplicates and unchanged names never write a category or event" do
    category = ProductCategory.create!(name: "Fruits")
    [ "", " ", "x" * 501 ].each do |reason|
      assert_no_changes -> { [ category.reload.attributes, ProductCategory.count, ProductCategoryEvent.count ] } do
        post admin_product_categories_path, params: { product_category: { name: "Autre", reason: } }
        assert_equal I18n.t("admin_categories.invalid"), flash[:alert]
        post admin_product_category_archival_path(category), params: { archival: { reason: } }
        assert_equal I18n.t("admin_categories.invalid"), flash[:alert]
      end
    end
    assert_no_difference "ProductCategoryEvent.count" do
      post admin_product_categories_path, params: { product_category: { name: "fruits", reason: "Doublon" } }
      assert_equal I18n.t("admin_categories.invalid"), flash[:alert]
      patch admin_product_category_path(category), params: { product_category: { name: "Fruits", reason: "Sans changement" } }
      assert_equal I18n.t("admin_categories.invalid"), flash[:alert]
    end
  end

  test "failure to write an event rolls back category creation and updates even inside the request transaction" do
    category = ProductCategory.create!(name: "Fruits")
    with_failed_create(ProductCategoryEvent) do
      assert_no_changes -> { [ category.reload.attributes, ProductCategory.count, ProductCategoryEvent.count ] } do
        post admin_product_categories_path, params: { product_category: { name: "Autre", reason: "Motif" } }
        assert_response :service_unavailable
        patch admin_product_category_path(category), params: { product_category: { name: "Autre", reason: "Motif" } }
        assert_response :service_unavailable
        post admin_product_category_archival_path(category), params: { archival: { reason: "Motif" } }
        assert_response :service_unavailable
      end
    end
  end

  test "seller without platform access and administrator without MFA cannot manage or read the journal" do
    category = ProductCategory.create!(name: "Fruits")
    sign_out
    sign_in_as(users(:two))
    assert_no_changes -> { [ category.reload.attributes, ProductCategoryEvent.count ] } do
      get admin_product_categories_path
      assert_response :forbidden
      post admin_product_category_archival_path(category), params: { archival: { reason: "Motif" } }
      assert_response :not_found
      get admin_product_category_events_path
      assert_response :forbidden
    end
    sign_out
    sign_in_as(@admin)
    get admin_product_categories_path
    assert_redirected_to new_session_path
  end

  test "journal requires a reason and logs each page and event before revealing records" do
    ProductCategoryManagement.create!(actor: @admin, name: "Fruits", reason: "Création")
    event = ProductCategoryEvent.sole
    get admin_product_category_events_path
    assert_response :success
    assert_no_match "Création", response.body
    assert_equal "private, no-store", response.headers["Cache-Control"]
    post access_admin_product_category_events_path, params: { access_reason: "  Vérification  " }
    assert_redirected_to admin_product_category_events_path
    get admin_product_category_events_path
    assert_response :success
    assert_match "Création", response.body
    assert PlatformAdminAccessLog.exists?(actor: @admin, subject_type: "ProductCategoryEventPage", subject_id: "index", reason: "Vérification")
    assert PlatformAdminAccessLog.exists?(actor: @admin, subject_type: "ProductCategoryEvent", subject_id: event.id.to_s, reason: "Vérification")
    post access_admin_product_category_events_path, params: { access_reason: " " }
    assert_equal I18n.t("admin_categories.reason_required"), flash[:alert]
    get admin_product_category_events_path
    assert_no_match "Création", response.body
    post access_admin_product_category_events_path, params: { access_reason: "Vérification" }
    travel 11.minutes
    get admin_product_category_events_path
    assert_response :success
    assert_no_match "Création", response.body
  end

  test "archiving a referenced category preserves the public stable link and blocks new assignments" do
    seller = users(:two)
    application = SellerApplication.create!(user: seller, status: "accepted")
    seller.update!(seller: true)
    shop = Shop.create!(user: seller, seller_application: application, name: "Ferme")
    category = ProductCategory.create!(name: "Fruits")
    product = ActsAsTenant.with_tenant(shop) { Product.create!(name: "Pomme", product_category: category, published: true) }
    patch admin_product_category_path(category), params: { product_category: { name: "Fruits locaux", reason: "Précision" } }
    post admin_product_category_archival_path(category), params: { archival: { reason: "Fin de gamme" } }
    assert_equal category.id, ActsAsTenant.with_tenant(shop) { product.reload.product_category_id }
    get catalog_products_path, params: { category_id: category.id }
    assert_select "article", text: /Pomme/
    assert_select "article p", text: "Fruits locaux"
    ActsAsTenant.with_tenant(shop) do
      assert_not Product.new(name: "Poire", product_category: category.reload).valid?
    end
    assert_raises(ActiveRecord::RecordNotDestroyed) { category.destroy! }
  end

  test "journal pagination traces every page and each displayed event" do
    21.times { |index| ProductCategoryManagement.create!(actor: @admin, name: "Catégorie #{index}", reason: "Test") }
    post access_admin_product_category_events_path, params: { access_reason: "Contrôle" }
    get admin_product_category_events_path
    assert_response :success
    assert_select "article", count: 20
    assert_equal 20, PlatformAdminAccessLog.where(subject_type: "ProductCategoryEvent").count
    get admin_product_category_events_path, params: { page: 2 }
    assert_response :success
    assert_select "article", count: 1
    assert_equal 21, PlatformAdminAccessLog.where(subject_type: "ProductCategoryEvent").count
    assert_equal 2, PlatformAdminAccessLog.where(subject_type: "ProductCategoryEventPage").count
  end

  test "journal audit failure prevents disclosure" do
    ProductCategoryManagement.create!(actor: @admin, name: "Fruits", reason: "Création")
    post access_admin_product_category_events_path, params: { access_reason: "Audit" }
    with_failed_create(PlatformAdminAccessLog) do
      get admin_product_category_events_path
      assert_response :service_unavailable
      assert_no_match "Création", response.body
    end
    assert_not PlatformAdminAccessLog.exists?(subject_type: "ProductCategoryEventPage")
  end

  private
    def with_failed_create(model)
      original = model.method(:create!)
      model.define_singleton_method(:create!) { |**| raise ActiveRecord::RecordInvalid, model.new }
      yield
    ensure
      model.define_singleton_method(:create!, original)
    end
end
