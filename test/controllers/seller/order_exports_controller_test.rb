require "test_helper"
require "csv"
require "pdf/reader"

class Seller::OrderExportsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @previous_setting = Rails.configuration.x.seller_order_export_enabled
    Rails.configuration.x.seller_order_export_enabled = true
    @owner = users(:one)
    @buyer = users(:two)
    @owner.update!(seller: true)
    application = SellerApplication.create!(user: @owner, status: "accepted")
    @shop = Shop.create!(user: @owner, seller_application: application, name: "Ferme synthétique")
    ActsAsTenant.with_tenant(@shop) do
      point = FulfillmentPoint.create!(name: "Ferme", mode: "pickup", location: "Adresse fictive")
      slot = point.fulfillment_slots.create!(shop: @shop, starts_at: 2.days.from_now,
        ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 10)
      @order = Order.create!(user: @buyer, fulfillment_slot: slot, submission_key: SecureRandom.uuid,
        summary_digest: "synthetic", summary: { "private" => "donnee confidentielle fictive" },
        subtotal_cents: 500, fee_cents: 0, total_cents: 500)
    end
    sign_in_as(@owner)
    @files = []
  end

  teardown do
    @files.each { |key| ActiveStorage::Blob.service.delete(key) }
    Rails.configuration.x.seller_order_export_enabled = @previous_setting
    Current.reset
  end

  test "owner downloads private CSV without buyer, totals or order details" do
    get new_seller_order_export_path
    assert_response :success
    assert_select "label[for=from]"
    assert_select "label[for=to]"
    export = generate
    get seller_order_export_path(export)
    assert_response :success
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_match(/attachment/, response.headers["Content-Disposition"])
    assert_equal "nosniff", response.headers["X-Content-Type-Options"]
    rows = CSV.parse(response.body, col_sep: ";")
    assert_equal [ "Numéro", "Date de création", "Statut" ], rows.first
    assert_equal @order.id.to_s, rows.last.first
    assert_equal 3, rows.last.size
    assert_not_includes response.body, @buyer.email_address
    assert_not_includes response.body, "donnee confidentielle fictive"
  end

  test "closed feature denies routes and hides link" do
    export = generate
    Rails.configuration.x.seller_order_export_enabled = false
    get new_seller_order_export_path
    assert_response :not_found
    post seller_order_exports_path, params: dates
    assert_response :not_found
    get seller_order_export_path(export)
    assert_response :not_found
    get seller_orders_path
    assert_select "a[href=?]", new_seller_order_export_path, count: 0
  end

  test "PDF selection downloads private binary with the correct MIME and filename" do
    get new_seller_order_export_path
    assert_select "select[name=export_format] option[value=pdf]"
    post seller_order_exports_path, params: dates.merge(export_format: "pdf")
    assert_response :success
    export = ActsAsTenant.with_tenant(@shop) { SellerOrderExport.order(:id).last! }
    @files << export.file.blob.key
    get seller_order_export_path(export)
    assert_response :success
    assert_equal "application/pdf", response.media_type
    assert_match(/commandes\.pdf/, response.headers["Content-Disposition"])
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_equal "nosniff", response.headers["X-Content-Type-Options"]
    assert_includes PDF::Reader.new(StringIO.new(response.body)).pages.first.text, @order.id.to_s
  end

  test "staff requires both rights and another session cannot download the owner's file" do
    export = generate
    staff = User.create!(email_address: "synthetic-http-staff@example.com", password: "password",
      email_verified_at: Time.current)
    membership = ActsAsTenant.with_tenant(@shop) { ShopStaffMembership.create!(user: staff, accepted_at: Time.current) }
    grant(membership, "exports")
    sign_in_as(staff)
    get new_seller_order_export_path
    assert_response :forbidden
    grant(membership, "orders")
    get new_seller_order_export_path
    assert_response :success
    get seller_order_export_path(export)
    assert_response :not_found
    staff_export = generate
    ActsAsTenant.with_tenant(@shop) { membership.permissions.where(permission: "exports").delete_all }
    get seller_order_export_path(staff_export)
    assert_response :not_found
    grant(membership, "exports")
    get seller_order_export_path(staff_export)
    assert_response :unprocessable_entity
  end

  test "invalid period gives an explicit error and does not create exports or journal entries" do
    ActsAsTenant.with_tenant(@shop) do
      assert_no_difference [ "SellerOrderExport.count", "SellerOrderExportEvent.count" ] do
        post seller_order_exports_path, params: { from: "2026-01-01", to: "2026-04-01" }
        assert_response :unprocessable_entity
        assert_includes response.body, "90 jours"
      end
    end
  end

  private
    def dates
      first, last = SellerOrderExportWorkflow.default_dates
      { from: first.iso8601, to: last.iso8601 }
    end

    def generate
      post seller_order_exports_path, params: dates
      assert_response :success
      export = ActsAsTenant.with_tenant(@shop) { SellerOrderExport.order(:id).last! }
      @files << export.file.blob.key
      export
    end

    def grant(membership, key)
      ActsAsTenant.with_tenant(@shop) do
        membership.permissions.create!(permission: key, granted_by: @owner, granted_at: Time.current)
      end
    end
end
