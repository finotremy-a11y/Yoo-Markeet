require "test_helper"

class ProductReportsTest < ActionDispatch::IntegrationTest
  setup do
    @seller = users(:one)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @seller.update!(seller: true)
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Ferme")
    @product = ActsAsTenant.with_tenant(@shop) { Product.create!(name: "Pomme", published: true) }
    @reporter = users(:two)
  end

  teardown { Current.reset }

  test "a report stays confidential and never suspends the product by itself" do
    sign_in_as(@reporter)
    post catalog_product_reports_path(@product), params: {
      category: "incomplete_or_misleading", reason: "Description à vérifier", reporter_id: @seller.id
    }
    assert_redirected_to catalog_product_path(@product)
    report = ActsAsTenant.with_tenant(@shop) { ProductReport.last }
    assert_equal @reporter.id, report.reporter_id
    assert_equal "none", ActsAsTenant.with_tenant(@shop) { @product.reload.moderation_status }
    get catalog_product_path(@product)
    assert_response :success
    assert_no_match "Description à vérifier", response.body

    sign_out
    sign_in_as(@seller)
    get edit_seller_product_path(@product)
    assert_no_match @reporter.email_address, response.body
    get admin_product_report_path(report)
    assert_response :not_found
  end

  test "only an MFA administrator with a logged reason can inspect a report" do
    report = ActsAsTenant.with_tenant(@shop) do
      ProductReport.create!(product: @product, reporter: @reporter, category: "third_party_rights", reason: "À examiner")
    end
    admin = User.create!(email_address: "admin@example.com", password: "password", password_confirmation: "password", email_verified_at: Time.current)
    admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Clé")
    MfaRecoveryCode.generate_for!(user: admin)
    PlatformAdminPromotion.call(user: admin)
    sign_in_as(admin)
    Current.session.update!(mfa_verified_at: Time.current)
    get admin_product_report_path(report)
    assert_redirected_to admin_product_reports_path
    post access_queue_admin_product_reports_path, params: { access_reason: "Examen du signalement" }
    get admin_product_report_path(report)
    assert_response :success
    assert_match @reporter.email_address, response.body
    assert PlatformAdminAccessLog.exists?(actor: admin, subject_type: "ProductReport", subject_id: report.id.to_s)
    post close_admin_product_report_path(report)
    assert_redirected_to admin_product_reports_path
    assert ActsAsTenant.with_tenant(@shop) { report.reload.closed_at? }
    assert_equal "none", ActsAsTenant.with_tenant(@shop) { @product.reload.moderation_status }
  end
end
