require "test_helper"

class Catalog::CategoriesControllerTest < ActionDispatch::IntegrationTest
  test "categories contain only distinct categories of public products" do
    seller = users(:one)
    application = SellerApplication.create!(user: seller, status: "accepted")
    seller.update!(seller: true)
    shop = Shop.create!(user: seller, seller_application: application, name: "Ferme")
    ActsAsTenant.with_tenant(shop) do
      Product.create!(name: "Pomme", category: "Fruits", published: true)
      Product.create!(name: "Poire", category: "Fruits", published: true)
      Product.create!(name: "Secret", category: "Privé")
    end
    get catalog_categories_path
    assert_response :success
    assert_select "a[href='#{catalog_products_path(category: "Fruits")}']", count: 1
    assert_no_match "Privé", response.body
  end
end
