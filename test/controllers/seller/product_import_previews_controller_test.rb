require "test_helper"

class Seller::ProductImportPreviewsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @previous_setting = Rails.configuration.x.product_import_preview_enabled
    Rails.configuration.x.product_import_preview_enabled = true
    @owner = users(:one)
    application = SellerApplication.create!(user: @owner, status: "accepted")
    @owner.update!(seller: true)
    @shop = Shop.create!(user: @owner, seller_application: application, name: "Ferme")
    ProductCategory.create!(name: "Fruits")
    sign_in_as(@owner)
  end

  teardown do
    Rails.configuration.x.product_import_preview_enabled = @previous_setting
    Current.reset
  end

  test "every preview page must be visited before confirming and replay does not repeat the import" do
    with_upload(21) do |upload|
      post seller_product_import_preview_path, params: { file: upload }
      assert_response :success
      assert_includes response.headers["Cache-Control"], "no-store"
      assert_select "h1", "Aperçu de l’import catalogue"
      assert_select "form[action=?]", seller_product_import_confirmation_path, count: 0
      token = css_select("input[name='token']").first["value"]
      assert_equal 0, ActsAsTenant.with_tenant(@shop) { Product.count }

      post seller_product_import_confirmation_path, params: { token: token }
      assert_response :unprocessable_entity
      post seller_product_import_preview_page_path, params: { token: token, page: "2" }
      assert_response :success
      assert_select "form[action=?]", seller_product_import_confirmation_path
      post seller_product_import_confirmation_path, params: { token: token }
      assert_response :success
      assert_match(/Produits créés : 21/, response.body)
      assert_equal 21, ActsAsTenant.with_tenant(@shop) { Product.count }
      post seller_product_import_confirmation_path, params: { token: token }
      assert_response :success
      assert_equal 21, ActsAsTenant.with_tenant(@shop) { Product.count }
    end
  end

  test "invalid input shows errors without catalogue writes" do
    with_upload(2, duplicate: true) do |upload|
      post seller_product_import_preview_path, params: { file: upload }
      assert_response :unprocessable_entity
      assert_select "[role=alert]", text: /Code présent plusieurs fois/
      assert_equal 0, ActsAsTenant.with_tenant(@shop) { Product.count }
    end
  end

  test "feature guard denies access and leaves the existing import available" do
    Rails.configuration.x.product_import_preview_enabled = false
    with_upload(1) do |upload|
      post seller_product_import_preview_path, params: { file: upload }
      assert_response :not_found
      assert_equal 0, ActsAsTenant.with_tenant(@shop) { Product.count }
    end
    get seller_products_path
    assert_response :success
    assert_select "form[action=?]", seller_product_import_path
    assert_select "form[action=?]", seller_product_import_preview_path, count: 0
  end

  test "an old token is unusable after the creator session ends" do
    with_upload(1) do |upload|
      post seller_product_import_preview_path, params: { file: upload }
      token = css_select("input[name='token']").first["value"]
      old_session = Session.find(Current.session.id)
      old_session.destroy!
      sign_in_as(@owner)
      post seller_product_import_confirmation_path, params: { token: token }
      assert_response :unprocessable_entity
      assert_equal 0, ActsAsTenant.with_tenant(@shop) { Product.count }
    end
  end

  test "a second session and a different shop cannot use the preview token" do
    with_upload(1) do |upload|
      post seller_product_import_preview_path, params: { file: upload }
      token = css_select("input[name='token']").first["value"]
      post seller_product_import_confirmation_path, params: { token: "#{token[0...-1]}!" }
      assert_response :unprocessable_entity
      altered = "#{token[0...-1]}#{token[-1] == 'A' ? 'B' : 'A'}"
      post seller_product_import_confirmation_path, params: { token: altered }
      assert_response :unprocessable_entity
      sign_in_as(@owner)
      post seller_product_import_confirmation_path, params: { token: token }
      assert_response :unprocessable_entity

      other = users(:two)
      application = SellerApplication.create!(user: other, status: "accepted")
      other.update!(seller: true)
      other_shop = Shop.create!(user: other, seller_application: application, name: "Autre ferme")
      sign_in_as(other)
      post seller_product_import_confirmation_path, params: { token: token }
      assert_response :unprocessable_entity
      assert_equal 0, ActsAsTenant.with_tenant(@shop) { Product.count }
      assert_equal 0, ActsAsTenant.with_tenant(other_shop) { Product.count }
    end
  end

  test "catalog staff can preview but withdrawn permission prevents confirmation" do
    staff = users(:two)
    membership = ActsAsTenant.with_tenant(@shop) do
      ShopStaffMembership.create!(user: staff, accepted_at: Time.current).tap do |member|
        member.permissions.create!(permission: "catalog", granted_by: @owner, granted_at: Time.current)
      end
    end
    sign_in_as(staff)
    with_upload(1) do |upload|
      post seller_product_import_preview_path, params: { file: upload }
      assert_response :success
      token = css_select("input[name='token']").first["value"]
      ActsAsTenant.with_tenant(@shop) { membership.permissions.where(permission: "catalog").delete_all }
      post seller_product_import_confirmation_path, params: { token: token }
      assert_response :not_found
      assert_equal 0, ActsAsTenant.with_tenant(@shop) { Product.count }
    end
  end

  test "preview escapes user supplied text" do
    Tempfile.create([ "synthetic-import", ".csv" ]) do |file|
      file.write(CSV.generate(col_sep: ";") do |csv|
        csv << ProductCsvPrevalidator::HEADERS
        csv << [ "A", "<script>alert(1)</script>", "", "Fruits", "3", "kg", "1", "1" ]
      end)
      file.flush
      upload = Rack::Test::UploadedFile.new(file.path, "text/csv", true, original_filename: "synthetic.csv")
      post seller_product_import_preview_path, params: { file: upload }
      assert_response :success
      assert_select "article script", count: 0
      assert_includes response.body, "&lt;script&gt;"
    end
  end

  private
    def with_upload(count, duplicate: false)
      Tempfile.create([ "synthetic-import", ".csv" ]) do |file|
        file.write(CSV.generate(col_sep: ";") do |csv|
          csv << ProductCsvPrevalidator::HEADERS
          count.times { |index| csv << [ duplicate ? "A" : "P#{index}", "Produit", "", "Fruits", "3", "kg", "1", "1" ] }
        end)
        file.flush
        yield Rack::Test::UploadedFile.new(file.path, "text/csv", true, original_filename: "synthetic.csv")
      end
    end
end
