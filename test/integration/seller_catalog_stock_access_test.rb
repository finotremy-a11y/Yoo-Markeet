require "test_helper"

# Bloc 13, increment 3 (catalogue and stock): each permission opens its own routes only, everything else
# stays refused, shops stay isolated and a withdrawn right applies to the next request.
class SellerCatalogStockAccessTest < ActionDispatch::IntegrationTest
  setup do
    @owner = users(:one)
    @shop = create_shop(@owner, "Ferme")
    @product = ActsAsTenant.with_tenant(@shop) do
      Product.create!(name: "Farine", category: "Épicerie", unit_code: "kg", minimum_quantity: 1, quantity_step: 1).tap do
        ProductInventory.create!(shop: @shop, product: _1, on_hand_quantity: 10, low_stock_threshold: 2)
      end
    end
    @other_owner = verified_user("other-owner@example.com")
    @other_shop = create_shop(@other_owner, "Autre ferme")
    @other_product = ActsAsTenant.with_tenant(@other_shop) do
      Product.create!(name: "Miel", unit_code: "kg", minimum_quantity: 1, quantity_step: 1).tap do
        ProductInventory.create!(shop: @other_shop, product: _1, on_hand_quantity: 7)
      end
    end
    @staff = verified_user("staff@example.com")
  end

  teardown { Current.reset }

  test "catalog alone opens the product sheets but neither stock nor the other domains" do
    add_member(@staff, %w[catalog])
    sign_in_as(@staff)

    get seller_products_path
    assert_response :success
    assert_select "h2", "Farine"
    assert_select "a[href=?]", seller_product_inventory_path(@product), count: 0
    get edit_seller_product_path(@product)
    assert_response :success
    assert_select "form[action=?]", seller_product_stock_movements_path(@product), count: 0
    assert_select "form[action=?]", seller_product_inventory_path(@product), count: 0
    assert_select "form[action=?]", seller_shop_media_path, count: 0

    patch seller_product_path(@product), params: { product: { name: "Farine de blé" }, pricing: { base: "2,40" } }
    assert_redirected_to seller_products_path
    post publish_seller_product_path(@product)
    assert_redirected_to seller_products_path
    ActsAsTenant.with_tenant(@shop) do
      @product.reload
      assert_equal "Farine de blé", @product.name
      assert @product.published?
      assert_equal 240, @product.price_rules.active.sole.price_cents
    end

    assert_stock_refused(@product)
    assert_other_domains_refused
  end

  test "stock alone opens the stock screens but not the product sheets" do
    add_member(@staff, %w[stock])
    sign_in_as(@staff)

    get seller_product_inventories_path
    assert_response :success
    assert_select "h2", "Farine"
    assert_select "h2", text: "Miel", count: 0
    get seller_product_inventory_path(@product)
    assert_response :success
    assert_select "form[action=?]", seller_product_stock_movements_path(@product)

    post seller_product_stock_movements_path(@product), params: { stock_movement: { movement_type: "receipt", quantity: "5", reason: "Livraison du moulin" } }
    assert_redirected_to seller_product_inventory_path(@product)
    patch seller_product_inventory_path(@product), params: { product_inventory: { low_stock_threshold: "3" } }
    assert_redirected_to seller_product_inventory_path(@product)
    ActsAsTenant.with_tenant(@shop) do
      inventory = @product.inventory.reload
      assert_equal 15, inventory.on_hand_quantity
      assert_equal 3, inventory.low_stock_threshold
      assert_equal @staff.id, inventory.stock_movements.order(:id).last.actor_id
    end

    assert_catalog_refused(@product)
    assert_other_domains_refused
  end

  test "catalog category selection is shop scoped and a previously open form loses access after withdrawal" do
    category = ProductCategory.create!(name: "Épicerie")
    membership = add_member(@staff, %w[catalog stock])
    sign_in_as(@staff)
    get edit_seller_product_path(@product)
    assert_response :success
    assert_select "select option[value='#{category.id}']"
    patch seller_product_path(@product), params: { product: { product_category_id: category.id } }
    assert_redirected_to seller_products_path
    assert_equal category.id, ActsAsTenant.with_tenant(@shop) { @product.reload.product_category_id }

    assert_no_changes -> { ActsAsTenant.with_tenant(@other_shop) { @other_product.reload.attributes } } do
      patch seller_product_path(@other_product), params: { product: { product_category_id: category.id } }
      assert_response :not_found
    end
    with_session(@owner) { ShopStaffWorkflow.new(actor: @owner, shop: @shop).update_permissions!(membership.id, %w[stock]) }
    assert_no_changes -> { ActsAsTenant.with_tenant(@shop) { @product.reload.attributes } } do
      patch seller_product_path(@product), params: { product: { product_category_id: "" } }
      assert_response :not_found
    end
  end

  test "product code assignment requires catalogue permission and remains shop scoped after withdrawal" do
    membership = add_member(@staff, %w[catalog stock])
    sign_in_as(@staff)
    patch seller_product_path(@product), params: { product: { code: "P01" } }
    assert_redirected_to seller_products_path
    assert_equal "P01", ActsAsTenant.with_tenant(@shop) { @product.reload.code }

    patch seller_product_path(@other_product), params: { product: { code: "P02" } }
    assert_response :not_found
    assert_nil ActsAsTenant.with_tenant(@other_shop) { @other_product.reload.code }

    with_session(@owner) { ShopStaffWorkflow.new(actor: @owner, shop: @shop).update_permissions!(membership.id, %w[stock]) }
    product = ActsAsTenant.with_tenant(@shop) { Product.create!(name: "Sans code") }
    patch seller_product_path(product), params: { product: { code: "P03" } }
    assert_response :not_found
    assert_nil ActsAsTenant.with_tenant(@shop) { product.reload.code }
  end

  test "catalog import is limited to the selected shop and denied after permission withdrawal" do
    category = ProductCategory.create!(name: "Épicerie")
    membership = add_member(@staff, %w[catalog stock])
    sign_in_as(@staff)
    Tempfile.create([ "catalog", ".csv" ]) do |file|
      file.write("name,unit,base_price,category,minimum_quantity,quantity_step\nProduit importé,kg,2.50,Épicerie,1,1\n")
      file.rewind
      upload = Rack::Test::UploadedFile.new(file.path, "text/csv", true, original_filename: "catalog.csv")
      assert_no_changes -> { ActsAsTenant.with_tenant(@other_shop) { [ Product.count, ProductPriceRule.count ] } } do
        post seller_product_import_path, params: { file: upload, shop_id: @other_shop.id }
        assert_redirected_to seller_products_path
        assert_equal I18n.t("flash.products.imported", count: 1, unresolved: 0), flash[:notice]
      end
      ActsAsTenant.with_tenant(@shop) do
        assert_equal category.id, Product.find_by!(name: "Produit importé").product_category_id
      end

      with_session(@owner) { ShopStaffWorkflow.new(actor: @owner, shop: @shop).update_permissions!(membership.id, %w[stock]) }
      assert_no_changes -> {
        ActsAsTenant.without_tenant { [ Product.count, ProductPriceRule.count, ProductCategory.count ] }
      } do
        post seller_product_import_path, params: { file: upload }
        assert_response :not_found
      end
    end
  end

  test "a collaborator without catalog or stock is refused both domains without any write" do
    add_member(@staff, %w[orders])
    sign_in_as(@staff)

    assert_catalog_refused(@product)
    assert_stock_refused(@product)
  end

  test "a collaborator never reaches the products of another shop" do
    add_member(@staff, %w[catalog stock])
    sign_in_as(@staff)

    get seller_products_path
    assert_select "h2", text: "Miel", count: 0
    get edit_seller_product_path(@other_product)
    assert_response :not_found
    patch seller_product_path(@other_product), params: { product: { name: "Volé" } }
    assert_response :not_found
    post publish_seller_product_path(@other_product)
    assert_response :not_found
    get seller_product_inventory_path(@other_product)
    assert_response :not_found
    post seller_product_stock_movements_path(@other_product), params: { stock_movement: { movement_type: "receipt", quantity: "5", reason: "Test" } }
    assert_response :not_found
    ActsAsTenant.with_tenant(@other_shop) do
      assert_equal "Miel", @other_product.reload.name
      assert_not @other_product.published?
      assert_equal 7, @other_product.inventory.reload.on_hand_quantity
    end
  end

  test "revoking the membership applies to the next request, even with a form already open" do
    membership = add_member(@staff, %w[catalog stock])
    sign_in_as(@staff)
    get edit_seller_product_path(@product)
    assert_response :success

    with_session(@owner) { ShopStaffWorkflow.new(actor: @owner, shop: @shop).revoke!(membership.id) }

    patch seller_product_path(@product), params: { product: { name: "Après révocation" } }
    assert_redirected_to shop_selection_path
    post seller_product_stock_movements_path(@product), params: { stock_movement: { movement_type: "receipt", quantity: "5", reason: "Après révocation" } }
    assert_redirected_to shop_selection_path
    get seller_product_inventories_path
    assert_redirected_to shop_selection_path
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "Farine", @product.reload.name
      assert_equal 10, @product.inventory.reload.on_hand_quantity
    end
  end

  test "withdrawing one permission keeps the other one only" do
    membership = add_member(@staff, %w[catalog stock])
    sign_in_as(@staff)
    get seller_product_inventory_path(@product)
    assert_response :success

    with_session(@owner) { ShopStaffWorkflow.new(actor: @owner, shop: @shop).update_permissions!(membership.id, %w[catalog]) }

    post seller_product_stock_movements_path(@product), params: { stock_movement: { movement_type: "receipt", quantity: "5", reason: "Après retrait" } }
    assert_response :not_found
    get edit_seller_product_path(@product)
    assert_response :success
    assert_select "form[action=?]", seller_product_stock_movements_path(@product), count: 0
    assert_equal 10, ActsAsTenant.with_tenant(@shop) { @product.inventory.reload.on_hand_quantity }
  end

  test "unpublishing stays shop scoped and is refused after catalog permission is withdrawn" do
    membership = add_member(@staff, %w[catalog stock])
    ActsAsTenant.with_tenant(@shop) { @product.update!(published: true) }
    ActsAsTenant.with_tenant(@other_shop) { @other_product.update!(published: true) }
    sign_in_as(@staff)
    get edit_seller_product_path(@product)
    assert_response :success

    assert_no_changes -> { ActsAsTenant.with_tenant(@other_shop) { @other_product.reload.attributes } } do
      post unpublish_seller_product_path(@other_product)
      assert_response :not_found
    end

    with_session(@owner) { ShopStaffWorkflow.new(actor: @owner, shop: @shop).update_permissions!(membership.id, %w[stock]) }
    assert_no_changes -> { ActsAsTenant.with_tenant(@shop) { @product.reload.attributes } } do
      assert_no_business_writes do
        post unpublish_seller_product_path(@product)
        assert_response :not_found
      end
    end
  end

  test "stock threshold and movements stay shop scoped and are refused after stock permission is withdrawn" do
    membership = add_member(@staff, %w[catalog stock])
    sign_in_as(@staff)
    get seller_product_inventory_path(@product)
    assert_response :success

    assert_no_changes -> { stock_snapshot(@other_shop, @other_product) } do
      patch seller_product_inventory_path(@other_product), params: { product_inventory: { low_stock_threshold: "9" } }
      assert_response :not_found
      post seller_product_stock_movements_path(@other_product), params: { stock_movement: { movement_type: "receipt", quantity: "5", reason: "Test" } }
      assert_response :not_found
    end

    with_session(@owner) { ShopStaffWorkflow.new(actor: @owner, shop: @shop).update_permissions!(membership.id, %w[catalog]) }
    assert_no_changes -> { stock_snapshot(@shop, @product) } do
      assert_no_business_writes do
        patch seller_product_inventory_path(@product), params: { product_inventory: { low_stock_threshold: "9" } }
        assert_response :not_found
        post seller_product_stock_movements_path(@product), params: { stock_movement: { movement_type: "receipt", quantity: "5", reason: "Après retrait" } }
        assert_response :not_found
      end
    end
  end

  test "a catalog collaborator handles a moderation review addressed to the owner" do
    suspend(@product)
    add_member(@staff, %w[catalog])
    stock_only = add_member(verified_user("stock-only@example.com"), %w[stock])
    sign_in_as(@staff)

    post seller_product_moderation_review_path(@product), params: { statement: "Étiquette corrigée" }
    review = ActsAsTenant.with_tenant(@shop) { ProductModerationReview.sole }
    assert_redirected_to seller_moderation_review_path(review)
    assert_equal @owner.id, review.seller_id
    assert_equal @staff.id, ActsAsTenant.with_tenant(@shop) { review.events.sole.actor_id }
    get seller_moderation_reviews_path
    assert_response :success
    get seller_moderation_review_path(review)
    assert_response :success

    sign_out
    sign_in_as(stock_only.user)
    get seller_moderation_reviews_path
    assert_response :not_found
    get seller_moderation_review_path(review)
    assert_response :not_found
  end

  test "the owner keeps the full product sheet and the stock screens" do
    add_member(@staff, %w[catalog])
    sign_in_as(@owner)

    get edit_seller_product_path(@product)
    assert_response :success
    assert_select "form[action=?]", seller_product_stock_movements_path(@product)
    assert_select "form[action=?]", seller_shop_media_path
    get seller_product_inventories_path
    assert_response :success
    post seller_product_stock_movements_path(@product), params: { stock_movement: { movement_type: "receipt", quantity: "1", reason: "Retour" } }
    assert_redirected_to edit_seller_product_path(@product)
    get seller_orders_path
    assert_response :success
  end

  private
    def assert_no_business_writes
      writes = []
      callback = lambda do |*, payload|
        sql = payload[:sql]
        writes << sql if sql.match?(/\A\s*(INSERT|UPDATE|DELETE)\b/i) &&
          !sql.match?(/\A\s*(INSERT INTO|UPDATE|DELETE FROM)\s+"sessions"/i)
      end
      assert_no_enqueued_jobs do
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
      end
      assert_empty writes
    end

    def stock_snapshot(shop, product)
      ActsAsTenant.with_tenant(shop) do
        [ product.inventory.reload.attributes, StockMovement.where(product:).order(:id).map(&:attributes) ]
      end
    end

    def assert_catalog_refused(product)
      assert_no_changes -> { ActsAsTenant.with_tenant(@shop) { [ Product.count, product.reload.attributes ] } } do
        get seller_products_path
        assert_response :not_found
        get new_seller_product_path
        assert_response :not_found
        get edit_seller_product_path(product)
        assert_response :not_found
        post seller_products_path, params: { product: { name: "Interdit" } }
        assert_response :not_found
        patch seller_product_path(product), params: { product: { name: "Interdit" } }
        assert_response :not_found
        post publish_seller_product_path(product)
        assert_response :not_found
        post seller_product_import_path
        assert_response :not_found
        get seller_moderation_reviews_path
        assert_response :not_found
      end
    end

    def assert_stock_refused(product)
      assert_no_changes -> { ActsAsTenant.with_tenant(@shop) { product.inventory.reload.attributes.except("updated_at") } } do
        get seller_product_inventories_path
        assert_response :not_found
        get seller_product_inventory_path(product)
        assert_response :not_found
        patch seller_product_inventory_path(product), params: { product_inventory: { low_stock_threshold: "9" } }
        assert_response :not_found
        post seller_product_stock_movements_path(product), params: { stock_movement: { movement_type: "receipt", quantity: "5", reason: "Interdit" } }
        assert_response :not_found
      end
    end

    def assert_other_domains_refused
      [ seller_orders_path, seller_posts_path, seller_weekly_offers_path, seller_staff_members_path, edit_shop_path ].each do |path|
        get path
        assert_not_equal 200, response.status, path
      end
    end

    def create_shop(user, name)
      application = SellerApplication.create!(user:, status: "accepted")
      user.update!(seller: true)
      Shop.create!(user:, seller_application: application, name:)
    end

    def verified_user(email)
      User.create!(email_address: email, password: "password-long-enough", email_verified_at: Time.current)
    end

    def with_session(user)
      previous = Current.session
      Current.session = user.sessions.create!
      yield
    ensure
      Current.session = previous
    end

    def add_member(user, permissions)
      invitation = with_session(@owner) do
        ShopStaffWorkflow.new(actor: @owner, shop: @shop).invite!(email: user.email_address, permissions:)
      end
      token = ActionMailer::Base.deliveries.last.body.to_s[/token=([\w-]+)/, 1]
      assert invitation && token
      with_session(user) { ShopStaffWorkflow.accept!(actor: user, token:) }
    end

    def suspend(product)
      admin = users(:two)
      admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Clé")
      MfaRecoveryCode.generate_for!(user: admin)
      PlatformAdminPromotion.call(user: admin)
      session = admin.sessions.create!(mfa_verified_at: Time.current)
      previous = Current.session
      Current.session = session
      ActsAsTenant.with_tenant(@shop) do
        product.moderate!(actor: admin, measure: "suspended", category: "legal_or_platform_rules",
          reason: "Étiquetage incomplet", corrections: "Compléter l’étiquette")
      end
    ensure
      Current.session = previous
    end
end
