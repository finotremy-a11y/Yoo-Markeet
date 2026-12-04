require "test_helper"
require "csv"
require "pdf/reader"

class Seller::ProfessionalCustomerExportsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @previous_setting = Rails.configuration.x.seller_professional_customer_export_enabled
    Rails.configuration.x.seller_professional_customer_export_enabled = true
    @owner = users(:one)
    @owner.update!(seller: true)
    application = SellerApplication.create!(user: @owner, status: "accepted")
    @shop = Shop.create!(user: @owner, seller_application: application, name: "Ferme synthétique")
    @customer = ActsAsTenant.with_tenant(@shop) do
      ProfessionalCustomer.create!(name: "Client synthétique", reference: "0007", instructions: "Instruction privée")
    end
    @keys = []
    sign_in_as(@owner)
  end

  teardown do
    @keys.each { ActiveStorage::Blob.service.delete(it) }
    Rails.configuration.x.seller_professional_customer_export_enabled = @previous_setting
    Current.reset
  end

  test "owner generates a private four-column CSV and source changes invalidate downloads" do
    get new_seller_professional_customer_export_path
    assert_response :success
    assert_select "input[name=from]", count: 0
    assert_select "input[name=shop_context_version]"
    export = generate
    get seller_professional_customer_export_path(export)
    assert_response :success
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_equal "nosniff", response.headers["X-Content-Type-Options"]
    assert_match(/attachment/, response.headers["Content-Disposition"])
    assert_equal 4, CSV.parse(response.body, col_sep: ";").last.size
    assert_not_includes response.body, "Instruction privée"
    ActsAsTenant.with_tenant(@shop) { @customer.update!(reference: "0008") }
    get seller_professional_customer_export_path(export)
    assert_response :unprocessable_entity
    assert_not_includes response.body, "0007"
  end

  test "closed flag hides the link and denies all export routes" do
    export = generate
    Rails.configuration.x.seller_professional_customer_export_enabled = false
    get seller_professional_customers_path
    assert_select "a[href=?]", new_seller_professional_customer_export_path, count: 0
    get new_seller_professional_customer_export_path
    assert_response :not_found
    post seller_professional_customer_exports_path
    assert_response :not_found
    get seller_professional_customer_export_path(export)
    assert_response :not_found
  end

  test "PDF selection serves binary with MIME and invalidates on source change" do
    get new_seller_professional_customer_export_path
    assert_select "select[name=export_format] option[value=pdf]"
    post seller_professional_customer_exports_path, params: { export_format: "pdf" }
    assert_response :success
    export = ActsAsTenant.with_tenant(@shop) { SellerProfessionalCustomerExport.order(:id).last! }
    @keys << export.file.blob.key
    get seller_professional_customer_export_path(export)
    assert_response :success
    assert_equal "application/pdf", response.media_type
    assert_match(/clients-professionnels\.pdf/, response.headers["Content-Disposition"])
    text = PDF::Reader.new(StringIO.new(response.body)).pages.first.text
    assert_includes text, "Client synthétique"
    assert_includes text, "0007"
    assert_not_includes text, "'0007"
    ActsAsTenant.with_tenant(@shop) { @customer.update!(reference: "0008") }
    get seller_professional_customer_export_path(export)
    assert_response :unprocessable_entity
  end

  test "neither right alone is sufficient and a different actor cannot retrieve a file" do
    owner_export = generate
    staff = User.create!(email_address: "http-pro-export@example.com", password: "password", email_verified_at: Time.current)
    membership = ActsAsTenant.with_tenant(@shop) { ShopStaffMembership.create!(user: staff, accepted_at: Time.current) }
    grant(membership, "professional_customers")
    sign_in_as(staff)
    get new_seller_professional_customer_export_path
    assert_response :not_found
    grant(membership, "exports")
    get new_seller_professional_customer_export_path
    assert_response :success
    get seller_professional_customer_export_path(owner_export)
    assert_response :not_found
    export = generate
    ActsAsTenant.with_tenant(@shop) { membership.permissions.find_by!(permission: "professional_customers").destroy! }
    get new_seller_professional_customer_export_path
    assert_response :forbidden
    grant(membership, "professional_customers")
    get seller_professional_customer_export_path(export)
    assert_response :unprocessable_entity
  end

  test "a platform role without shop access cannot export the directory" do
    outsider = users(:two)
    outsider.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Clé")
    MfaRecoveryCode.generate_for!(user: outsider)
    PlatformAdminPromotion.call(user: outsider)
    sign_in_as(outsider)
    Current.session.update!(mfa_verified_at: Time.current)
    post seller_professional_customer_exports_path
    assert_response :not_found
  end

  test "a group administrator has no seller export access" do
    outsider = users(:two)
    ActsAsTenant.with_tenant(@shop) do
      group = Group.create!(name: "Groupe synthétique")
      GroupMembership.create!(group: group, user: outsider, role: "primary", joined_at: Time.current)
    end
    sign_in_as(outsider)
    post seller_professional_customer_exports_path
    assert_response :not_found
  end

  private
    def generate
      post seller_professional_customer_exports_path
      assert_response :success
      export = ActsAsTenant.with_tenant(@shop) { SellerProfessionalCustomerExport.order(:id).last! }
      @keys << export.file.blob.key
      export
    end

    def grant(membership, key)
      ActsAsTenant.with_tenant(@shop) do
        membership.permissions.create!(permission: key, granted_by: @owner, granted_at: Time.current)
      end
    end
end
