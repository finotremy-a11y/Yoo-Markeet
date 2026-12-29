require "test_helper"
require "stringio"

class Seller::ProductsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @seller = users(:one)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @seller.update!(seller: true)
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Ferme")
    sign_in_as(@seller)
  end

  test "empty tax fields from the form remain unknown on creation and update" do
    post seller_products_path, params: {
      product: { name: "Produit sans TVA connue", tax_rate_percent: "", tax_treatment: "" },
      pricing: { base: "2.00" }
    }
    assert_redirected_to seller_products_path
    product = ActsAsTenant.with_tenant(@shop) { Product.find_by!(name: "Produit sans TVA connue") }
    assert_nil product.tax_rate_percent
    assert_nil product.tax_treatment

    patch seller_product_path(product), params: {
      product: { name: "Produit modifié", tax_rate_percent: "", tax_treatment: "" },
      pricing: { base: "2.00" }
    }
    assert_redirected_to seller_products_path
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "Produit modifié", product.reload.name
      assert_nil product.tax_rate_percent
      assert_nil product.tax_treatment
    end
  end

  test "invalid or incomplete fiscal inputs remain rejected" do
    [ { tax_rate_percent: " " }, { tax_rate_percent: "5.50001" },
      { tax_rate_percent: "101" }, { tax_treatment: "unknown" } ].each do |fiscal|
      assert_no_difference -> { ActsAsTenant.with_tenant(@shop) { Product.count } } do
        post seller_products_path, params: {
          product: { name: "Produit refusé", tax_rate_percent: "", tax_treatment: "" }.merge(fiscal)
        }
        assert_response :unprocessable_entity
      end
    end
    assert_no_difference -> { ActsAsTenant.with_tenant(@shop) { Product.count } } do
      post seller_products_path, params: {
        product: { name: "Tarif fiscal incomplet", tax_rate_percent: "", tax_treatment: "" },
        pricing: { base: "2.00", base_basis: "ht", base_gross_ht: "2.00" }
      }
      assert_response :unprocessable_entity
    end
  end

  test "clearing tax metadata cannot bypass an active TTC tariff" do
    product, rule = ActsAsTenant.with_tenant(@shop) do
      item = Product.create!(name: "Produit TTC", tax_rate_percent: BigDecimal("20"), tax_treatment: "taxable")
      ProductPricing.replace_rules!(product: item, actor: @seller, values: {
        "base" => "12.00", "base_basis" => "ttc", "base_gross_ht" => "10.00"
      })
      [ item, item.price_rules.active.sole ]
    end
    [
      { product: { tax_rate_percent: "", tax_treatment: "" } },
      { product: { tax_rate_percent: "", tax_treatment: "" },
        pricing: { base: "12.00", base_basis: "ttc", base_gross_ht: "10.00" } }
    ].each_with_index do |parameters, index|
      patch seller_product_path(product), params: parameters
      assert_response :unprocessable_entity
      assert_select "[role=alert]", text: /sans remplacer explicitement les tarifs TTC actifs/ if index.zero?
      ActsAsTenant.with_tenant(@shop) do
        assert_equal BigDecimal("20"), product.reload.tax_rate_percent
        assert_equal "taxable", product.tax_treatment
        assert_nil rule.reload.superseded_at
        assert_equal "ttc", rule.price_basis
      end
    end
  end

  test "seller identifies and completes incomplete fiscal tariffs without guessing historical values" do
    post seller_products_path, params: {
      product: { name: "Farine fiscale", unit_code: "kg", minimum_quantity: "0.5", quantity_step: "0.5" },
      pricing: { base: "2.00" }
    }
    product = ActsAsTenant.with_tenant(@shop) { Product.find_by!(name: "Farine fiscale") }
    old_rule = ActsAsTenant.with_tenant(@shop) { product.price_rules.active.sole }
    get seller_products_path
    assert_response :success
    assert_includes response.body, I18n.t("fiscal_confirmation.incomplete_product")
    assert_select "a[href='#{edit_seller_product_path(product)}']"
    patch seller_product_path(product), params: {
      product: { tax_rate_percent: "5.5", tax_treatment: "taxable" },
      pricing: { base: "2.00", base_basis: "ht", base_gross_ht: "2.00" }
    }
    assert_redirected_to seller_products_path
    ActsAsTenant.with_tenant(@shop) do
      assert_empty ProductPricing.incomplete_fiscal_rule_ids(product: product.reload)
      assert_nil old_rule.reload.price_basis
      assert_not_nil old_rule.superseded_at
    end
    get seller_products_path
    assert_not_includes response.body, I18n.t("fiscal_confirmation.incomplete_product")
  end

  test "a seller creates and edits a private product assigned to their shop" do
    get new_seller_product_path
    assert_response :success
    post seller_products_path, params: { product: { name: "Tomates", category: "Légumes", shop_id: 0, published: true } }
    assert_redirected_to seller_products_path
    product = ActsAsTenant.with_tenant(@shop) { Product.find_by!(name: "Tomates") }
    assert_equal @shop.id, product.shop_id
    assert_not product.published?
    get seller_products_path
    assert_response :success
    assert_select "h2", "Tomates"
    patch seller_product_path(product), params: { product: { name: "Tomates anciennes", origin: "Albi" } }
    assert_redirected_to seller_products_path
    assert_equal "Tomates anciennes", ActsAsTenant.with_tenant(@shop) { product.reload.name }
  end

  test "a seller assigns an optional code once and a forged change is rejected" do
    product = ActsAsTenant.with_tenant(@shop) { Product.create!(name: "Tomates") }
    get edit_seller_product_path(product)
    assert_select "input[name='product[code]']"
    patch seller_product_path(product), params: { product: { code: " P-01 " } }
    assert_redirected_to seller_products_path
    assert_equal "P-01", ActsAsTenant.with_tenant(@shop) { product.reload.code }
    get edit_seller_product_path(product)
    assert_select "input[name='product[code]']", count: 0
    assert_select "p", text: "P-01"
    [ "P-02", "" ].each do |code|
      patch seller_product_path(product), params: { product: { name: "Non enregistré", code: } }
      assert_response :unprocessable_entity
      assert_select "[role=alert]", text: /ne peut pas être modifié ou effacé/
      ActsAsTenant.with_tenant(@shop) do
        assert_equal "Tomates", product.reload.name
        assert_equal "P-01", product.code
      end
    end
  end

  test "creating products handles valid, invalid and duplicate codes without partial writes" do
    post seller_products_path, params: { product: { name: "Pomme", code: " 001/LOT " } }
    assert_redirected_to seller_products_path
    assert_equal "001/LOT", ActsAsTenant.with_tenant(@shop) { Product.find_by!(name: "Pomme").code }

    [ [ "-LOT", /doit comporter/ ], [ "001/LOT", /déjà utilisé/ ] ].each do |code, message|
      assert_no_difference -> { ActsAsTenant.with_tenant(@shop) { Product.count } } do
        post seller_products_path, params: { product: { name: "Refusé", code: }, pricing: { base: "3.25" } }
        assert_response :unprocessable_entity
        assert_select "[role=alert]", text: message
        assert_select "input[name='pricing[base]'][value='3.25']"
      end
    end
  end

  test "an invalid price rolls back an initial code assignment" do
    product = ActsAsTenant.with_tenant(@shop) { Product.create!(name: "Pomme") }
    patch seller_product_path(product), params: { product: { name: "Non enregistré", code: "P01" }, pricing: { base: "invalide" } }
    assert_response :unprocessable_entity
    assert_select "[role=alert]", text: /règles de prix ou de quantité/
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "Pomme", product.reload.name
      assert_nil product.code
      assert_empty product.price_rules
    end
  end

  test "a seller configures a canonical unit, exact order rules, and a cent-exact base price" do
    post seller_products_path, params: {
      product: { name: "Pois chiches", unit_code: "kg", minimum_quantity: "0,500", quantity_step: "0,250" },
      pricing: { base: "3,25" }
    }

    assert_redirected_to seller_products_path
    product = ActsAsTenant.with_tenant(@shop) { Product.find_by!(name: "Pois chiches") }
    assert_equal "kg", product.unit_code
    assert_equal "kg", product.unit
    assert ActsAsTenant.with_tenant(@shop) { product.orderable_configuration? }
    assert_equal 325, ActsAsTenant.with_tenant(@shop) { product.price_rules.active.sole.price_cents }
  end

  test "seller forms select active global categories or no category without creating a category" do
    category = ProductCategory.create!(name: "Légumes")
    archived = ProductCategory.create!(name: "Ancienne", archived_at: Time.current)
    get new_seller_product_path
    assert_select "input[name='product[category]']", count: 0
    assert_select "select[name='product[product_category_id]']", count: 1
    assert_select "select[name='product[product_category_id]'] option[value='#{category.id}']", text: category.name
    assert_select "select[name='product[product_category_id]'] option[value='#{archived.id}']", count: 0
    assert_no_difference "ProductCategory.count" do
      post seller_products_path, params: { product: { name: "Tomates", product_category_id: category.id, category: "Inventée" } }
    end
    assert_redirected_to seller_products_path
    product = ActsAsTenant.with_tenant(@shop) { Product.find_by!(name: "Tomates") }
    assert_equal category.id, product.product_category_id
    assert_nil product.category
    get seller_products_path
    assert_select "article", text: /Légumes/
    post seller_products_path, params: { product: { name: "Sans catégorie", product_category_id: "" } }
    assert_redirected_to seller_products_path
    assert_nil ActsAsTenant.with_tenant(@shop) { Product.find_by!(name: "Sans catégorie").product_category_id }
  end

  test "an archived assignment stays editable and historical text is never rewritten" do
    category = ProductCategory.create!(name: "Légumes")
    product = ActsAsTenant.with_tenant(@shop) do
      Product.create!(name: "Tomates", category: "Ancien libellé", product_category: category)
    end
    category.update!(archived_at: Time.current)
    get edit_seller_product_path(product)
    assert_response :success
    assert_select "select option[selected][value='#{category.id}']", text: /archivée/
    assert_select "p", text: /Ancien libellé/
    patch seller_product_path(product), params: { product: { name: "Tomates anciennes", product_category_id: category.id } }
    assert_redirected_to seller_products_path
    ActsAsTenant.with_tenant(@shop) do
      assert_equal category.id, product.reload.product_category_id
      assert_equal "Ancien libellé", product.category
    end
    patch seller_product_path(product), params: { product: { product_category_id: "" } }
    assert_redirected_to seller_products_path
    ActsAsTenant.with_tenant(@shop) do
      assert_nil product.reload.product_category_id
      assert_equal "Ancien libellé", product.category
    end
  end

  test "an archived or malformed selection rolls back product and price changes and renders the form" do
    category = ProductCategory.create!(name: "Légumes")
    product = ActsAsTenant.with_tenant(@shop) { Product.create!(name: "Tomates", category: "Ancien libellé") }
    get edit_seller_product_path(product)
    category.update!(archived_at: Time.current)
    [ category.id, "123abc", { id: category.id } ].each do |id|
      patch seller_product_path(product), params: {
        product: { name: "Non enregistré", product_category_id: id }, pricing: { base: "3.25" }
      }
      assert_response :unprocessable_entity
      assert_select "[role=alert]", text: /catégorie globale active/
      assert_select "select[name='product[product_category_id]']"
      assert_select "input[name='pricing[base]'][value='3.25']"
      ActsAsTenant.with_tenant(@shop) do
        assert_equal "Tomates", product.reload.name
        assert_nil product.product_category_id
        assert_empty product.price_rules
      end
    end
    assert_no_difference -> { ActsAsTenant.with_tenant(@shop) { Product.count } } do
      post seller_products_path, params: { product: { name: "Refusé", product_category_id: category.id } }
      assert_response :unprocessable_entity
      assert_select "select[name='product[product_category_id]']"
    end
  end

  test "a seller can record an audited stock movement and configure a low-stock threshold" do
    product = ActsAsTenant.with_tenant(@shop) do
      Product.create!(name: "Miel", unit_code: "piece", minimum_quantity: 1, quantity_step: 1)
    end

    post seller_product_stock_movements_path(product), params: {
      stock_movement: { movement_type: "receipt", quantity: "4", reason: "Réception fournisseur" }
    }
    assert_redirected_to edit_seller_product_path(product)
    patch seller_product_inventory_path(product), params: {
      product_inventory: { low_stock_threshold: "1" }
    }
    assert_redirected_to edit_seller_product_path(product)

    ActsAsTenant.with_tenant(@shop) do
      inventory = product.inventory
      assert_equal BigDecimal("4"), inventory.on_hand_quantity
      assert_equal BigDecimal("1"), inventory.low_stock_threshold
      assert_equal "receipt", inventory.stock_movements.sole.movement_type
    end
  end

  test "a seller imports CSV rows through the authorized product route" do
    category = ProductCategory.create!(name: "Légumes")
    Tempfile.create([ "products", ".csv" ]) do |file|
      file.write("name,unit,minimum_quantity,quantity_step,base_price,category\nHaricots,kg,0.5,0.25,4.20,Légumes\n")
      file.rewind
      upload = Rack::Test::UploadedFile.new(file.path, "text/csv", true, original_filename: "products.csv")

      post seller_product_import_path, params: { file: upload }

      assert_redirected_to seller_products_path
      assert_equal I18n.t("flash.products.imported", count: 1, unresolved: 0), flash[:notice], flash.to_hash.inspect
      product = ActsAsTenant.with_tenant(@shop) { Product.find_by!(name: "Haricots") }
      assert_not product.published?
      assert_equal category.id, product.product_category_id
      assert_equal 420, ActsAsTenant.with_tenant(@shop) { product.price_rules.active.sole.price_cents }
    end
  end

  test "invalid import category displays a refusal and saves no products or prices" do
    Tempfile.create([ "products", ".csv" ]) do |file|
      file.write("name,unit,base_price,category,minimum_quantity,quantity_step\nHaricots,kg,4.20,,1,1\nRefusé,kg,2.00,Inconnue,1,1\n")
      file.rewind
      upload = Rack::Test::UploadedFile.new(file.path, "text/csv", true, original_filename: "products.csv")
      ActsAsTenant.with_tenant(@shop) do
        assert_no_difference [ "Product.count", "ProductPriceRule.count", "ProductCategory.count" ] do
          post seller_product_import_path, params: { file: upload }
          assert_redirected_to seller_products_path
          assert_equal I18n.t("flash.products.import_invalid"), flash[:alert]
        end
      end
    end
  end

  test "a seller cannot read or modify another shop's product" do
    other = users(:two)
    application = SellerApplication.create!(user: other, status: "accepted")
    other.update!(seller: true)
    other_shop = Shop.create!(user: other, seller_application: application, name: "Autre ferme")
    product = ActsAsTenant.with_tenant(other_shop) { Product.create!(name: "Privé") }

    get edit_seller_product_path(product)
    assert_response :not_found
    patch seller_product_path(product), params: { product: { name: "Intrusion" } }
    assert_response :not_found
    assert_equal "Privé", ActsAsTenant.with_tenant(other_shop) { product.reload.name }
    get seller_products_path
    assert_response :success
    assert_select "h2", text: "Privé", count: 0
  end

  test "a product cannot be queried without a tenant" do
    assert_raises(ActsAsTenant::Errors::NoTenantSet) { Product.count }
  end

  test "a closed shop cannot manage products" do
    @shop.update!(closed_at: Time.current)
    get seller_products_path
    assert_response :forbidden
  end

  test "product lists are paginated" do
    ActsAsTenant.with_tenant(@shop) do
      21.times { |index| Product.create!(name: format("Produit %02d", index)) }
    end
    get seller_products_path
    assert_response :success
    assert_select "article", count: 20
    get seller_products_path(page: 2)
    assert_response :success
    assert_select "article", count: 1
  end

  test "a seller publishes directly and may withdraw the product" do
    product = ActsAsTenant.with_tenant(@shop) { Product.create!(name: "Tomates") }
    post publish_seller_product_path(product)
    assert_redirected_to seller_products_path
    assert ActsAsTenant.with_tenant(@shop) { product.reload.published? }
    post unpublish_seller_product_path(product)
    assert_redirected_to seller_products_path
    assert_not ActsAsTenant.with_tenant(@shop) { product.reload.published? }
  end

  test "suspension prevents publication but not corrections" do
    product = ActsAsTenant.with_tenant(@shop) { Product.create!(name: "Tomates", moderation_status: "suspended") }
    post publish_seller_product_path(product)
    assert_redirected_to seller_products_path
    assert_equal I18n.t("flash.products.suspended"), flash[:alert]
    patch seller_product_path(product), params: { product: { name: "Tomates corrigées", moderation_status: "none", published: true } }
    assert_redirected_to seller_products_path
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "Tomates corrigées", product.reload.name
      assert_not product.published?
      assert_equal "suspended", product.moderation_status
    end
  end
end
