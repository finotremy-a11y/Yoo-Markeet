require "test_helper"

class Seller::ProductCodeCorrectionsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @previous_setting = Rails.configuration.x.product_code_correction_enabled
    Rails.configuration.x.product_code_correction_enabled = true
    @owner = users(:one)
    application = SellerApplication.create!(user: @owner, status: "accepted")
    @owner.update!(seller: true)
    @shop = Shop.create!(user: @owner, seller_application: application, name: "Ferme synthétique")
    @product = ActsAsTenant.with_tenant(@shop) { Product.create!(name: "Pomme", code: "P01") }
    sign_in_as(@owner)
  end

  teardown do
    Rails.configuration.x.product_code_correction_enabled = @previous_setting
    Current.reset
  end

  test "owner previews without writes and confirms using a password with no store responses" do
    get new_seller_product_code_correction_path(@product)
    assert_response :success
    assert_select "label[for=new_code]"
    assert_select "label[for=reason]"
    token = preview
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_select "input[type=password][autocomplete=current-password]"
    assert_equal "P01", @product.reload.code
    post seller_product_code_correction_path(@product), params: { token:, password: "incorrect" }
    assert_response :unprocessable_entity
    assert_equal "P01", @product.reload.code
    post seller_product_code_correction_path(@product), params: { token:, password: "password" }
    assert_redirected_to edit_seller_product_path(@product)
    assert_equal "P02", @product.reload.code
    post seller_product_code_correction_path(@product), params: { token:, password: "password" }
    assert_redirected_to edit_seller_product_path(@product)
    assert_equal 1, ActsAsTenant.with_tenant(@shop) { ProductCodeCorrection.count }
  end

  test "disabled guard refuses all routes and hides the link" do
    token = preview
    Rails.configuration.x.product_code_correction_enabled = false
    get new_seller_product_code_correction_path(@product)
    assert_response :not_found
    post seller_product_code_correction_preview_path(@product), params: { new_code: "P02", reason: "Correction de saisie" }
    assert_response :not_found
    post seller_product_code_correction_path(@product), params: { token:, password: "password" }
    assert_response :not_found
    get edit_seller_product_path(@product)
    assert_select "a[href=?]", new_seller_product_code_correction_path(@product), count: 0
    assert_equal "P01", @product.reload.code
  end

  test "a catalogue collaborator and another owner cannot correct or use the owners token" do
    token = preview
    staff = users(:two)
    ActsAsTenant.with_tenant(@shop) do
      membership = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      membership.permissions.create!(permission: "catalog", granted_by: @owner, granted_at: Time.current)
    end
    sign_in_as(staff)
    get new_seller_product_code_correction_path(@product)
    assert_response :not_found
    post seller_product_code_correction_path(@product), params: { token:, password: "password" }
    assert_response :not_found
    assert_equal "P01", @product.reload.code

    application = SellerApplication.create!(user: staff, status: "accepted")
    staff.update!(seller: true)
    other_shop = Shop.create!(user: staff, seller_application: application, name: "Autre ferme")
    other_product = ActsAsTenant.with_tenant(other_shop) { Product.create!(name: "Autre pomme", code: "P01") }
    sign_in_as(staff)
    patch shop_selection_path, params: { shop_selection: { shop_id: other_shop.id, version: Current.session.shop_context_version } }
    assert_response :see_other
    post seller_product_code_correction_path(other_product), params: { token:, password: "password", shop_context_version: Current.session.reload.shop_context_version }
    assert_response :unprocessable_entity
    assert_equal "P01", other_product.reload.code
    assert_equal "P01", @product.reload.code
  end

  test "token cannot move to another product or another session and preview escapes text" do
    token = preview(reason: "<script>alert('example')</script>")
    assert_select "script", text: /example/, count: 0
    other = ActsAsTenant.with_tenant(@shop) { Product.create!(name: "Raisin", code: "R01") }
    post seller_product_code_correction_path(other), params: { token:, password: "password" }
    assert_response :unprocessable_entity
    assert_equal "P01", @product.reload.code
    sign_in_as(@owner)
    post seller_product_code_correction_path(@product), params: { token:, password: "password" }
    assert_response :unprocessable_entity
    assert_equal "P01", @product.reload.code
  end

  private
    def preview(reason: "Correction de saisie")
      post seller_product_code_correction_preview_path(@product), params: { new_code: "P02", reason: }
      assert_response :success
      css_select("input[name=token]").first["value"]
    end
end
