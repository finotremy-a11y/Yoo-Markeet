require "test_helper"

class Catalog::CategoriesControllerTest < ActionDispatch::IntegrationTest
  setup do
    seller = users(:one)
    application = SellerApplication.create!(user: seller, status: "accepted")
    seller.update!(seller: true)
    @shop = Shop.create!(user: seller, seller_application: application, name: "Ferme")
    ActsAsTenant.with_tenant(@shop) do
      Product.create!(name: "Pomme", category: "Fruits", published: true)
      Product.create!(name: "Poire", category: "Fruits", published: true)
      Product.create!(name: "Secret", category: "Privé")
    end
  end

  test "categories contain only distinct categories of public products" do
    get catalog_categories_path
    assert_response :success
    assert_select "a[href='#{catalog_products_path(category: "Fruits")}']", count: 1
    assert_no_match "Privé", response.body
  end

  test "reference and legacy links remain distinct and recategorization removes stale legacy links" do
    category = ProductCategory.create!(name: "Fruits")
    hidden = ProductCategory.create!(name: "Catégorie privée")
    suspended = ProductCategory.create!(name: "Catégorie masquée")
    ActsAsTenant.with_tenant(@shop) do
      @product = Product.find_by!(name: "Pomme")
      @product.update!(product_category: category)
      Product.create!(name: "Brouillon", product_category: hidden)
      product = Product.create!(name: "Masqué", product_category: suspended, published: true)
      product.update!(moderation_status: "suspended")
    end
    get catalog_categories_path
    assert_select "a[href='#{catalog_products_path(category_id: category.id)}']", text: "Fruits", count: 1
    assert_select "a[href='#{catalog_products_path(category: "Fruits")}']", count: 1
    assert_no_match hidden.name, response.body
    assert_no_match suspended.name, response.body

    ActsAsTenant.with_tenant(@shop) { Product.find_by!(name: "Poire").update!(product_category: category) }
    category.update!(name: "Fruits de saison", archived_at: Time.current)
    get catalog_categories_path
    assert_select "a[href='#{catalog_products_path(category_id: category.id)}']", text: "Fruits de saison", count: 1
    assert_select "a[href='#{catalog_products_path(category: "Fruits")}']", count: 0
    @shop.update!(closed_at: Time.current)
    get catalog_categories_path
    assert_select "li", count: 0
  end

  test "mixed reference and legacy categories are paginated without duplicates" do
    ActsAsTenant.with_tenant(@shop) do
      21.times do |index|
        category = ProductCategory.create!(name: format("Catégorie %02d", index))
        2.times { Product.create!(name: "Produit", product_category: category, published: true) }
      end
    end
    get catalog_categories_path
    assert_response :success
    assert_select "li", count: 20
    get catalog_categories_path, params: { page: 2 }
    assert_response :success
    assert_select "li", count: 2
  end
end
