require "test_helper"
require "stringio"

class ProductCodeCorrectionWorkflowTest < ActiveSupport::TestCase
  setup do
    @previous_setting = Rails.configuration.x.product_code_correction_enabled
    @previous_import_setting = Rails.configuration.x.product_import_preview_enabled
    Rails.configuration.x.product_code_correction_enabled = true
    Rails.configuration.x.product_import_preview_enabled = true
    @owner = users(:one)
    application = SellerApplication.create!(user: @owner, status: "accepted")
    @owner.update!(seller: true)
    @shop = Shop.create!(user: @owner, seller_application: application, name: "Ferme synthétique")
    Current.session = @owner.sessions.create!
    ActsAsTenant.with_tenant(@shop) do
      @product = Product.create!(name: "Pomme", code: "P01")
      @category = ProductCategory.create!(name: "Fruits synthétiques")
    end
  end

  teardown do
    Rails.configuration.x.product_code_correction_enabled = @previous_setting
    Rails.configuration.x.product_import_preview_enabled = @previous_import_setting
    Current.reset
  end

  test "preview is read only and confirmation atomically reserves records and invalidates only pending imports" do
    ActsAsTenant.with_tenant(@shop) do
      pending = prepare_import
      confirmed_token = prepare_import
      confirmed = ProductImportWorkflow.confirm!(token: confirmed_token, shop: @shop, actor: @owner)
      receipt = ProductImportPreview.find_by!(state: "confirmed")
      old_updated_at = @product.updated_at
      token = nil
      assert_no_difference [ "ProductCodeReservation.count", "ProductCodeCorrection.count", "ProductImportPreview.count" ] do
        token = preview
      end
      assert_equal "P01", @product.reload.code
      correction = confirm(token)
      assert_equal "P02", @product.reload.code
      assert_equal [ "P01", "P02" ], ProductCodeReservation.where(product: @product).order(:id).pluck(:code)
      assert_equal [ @owner.id, "P01", "P02", "Correction de saisie" ],
        correction.attributes.values_at("actor_id", "previous_code", "new_code", "reason")
      assert_equal 0, ProductImportPreview.where(state: "pending").count
      assert receipt.reload.confirmed?
      assert_equal confirmed, ProductImportWorkflow.confirm!(token: confirmed_token, shop: @shop, actor: @owner)
      assert_raises(ProductImportWorkflow::Unavailable) { ProductImportWorkflow.review!(token: pending, page: "1", shop: @shop, actor: @owner) }
      assert @product.updated_at >= old_updated_at
      assert_no_difference [ "ProductCodeCorrection.count", "ProductCodeReservation.count" ] do
        assert_equal correction, confirm(token)
      end
    end
  end

  test "wrong password expired tampered foreign product and ended sessions cannot confirm" do
    ActsAsTenant.with_tenant(@shop) do
      token = preview
      assert_rejected(:password) { confirm(token, password: "incorrect") }
      assert_rejected(:unavailable) { confirm("#{token}!") }
      other = Product.create!(name: "Autre", code: "A01")
      assert_rejected(:unavailable) { confirm(token, product_id: other.id) }
      travel 11.minutes do
        assert_rejected(:unavailable) { confirm(token) }
      end
      ShopSelection.select!(user: @owner, session: Current.session, shop_id: @shop.id,
        version: Current.session.shop_context_version)
      assert_rejected(:unavailable) { confirm(token) }
      Current.session.destroy!
      Current.session = @owner.sessions.create!
      assert_rejected(:unavailable) { confirm(token) }
      assert_equal "P01", @product.reload.code
      assert_equal 0, ProductCodeCorrection.count
    end
  end

  test "only the active owner in an open selected shop can prepare or confirm and the guard stays closed" do
    ActsAsTenant.with_tenant(@shop) do
      token = preview
      Rails.configuration.x.product_code_correction_enabled = false
      assert_raises(Pundit::NotAuthorizedError) { confirm(token) }
      Rails.configuration.x.product_code_correction_enabled = true
      @shop.update!(closed_at: Time.current)
      assert_raises(Pundit::NotAuthorizedError) { confirm(token) }
      @shop.update!(closed_at: nil)
      @owner.update!(seller: false)
      assert_raises(Pundit::NotAuthorizedError) { confirm(token) }
      @owner.update!(seller: true)
      Current.session = users(:two).sessions.create!
      assert_raises(Pundit::NotAuthorizedError) { confirm(token) }
      assert_equal "P01", @product.reload.code
    end
  end

  test "old codes never return and shop aware prevalidation rejects them without changing historic imports" do
    ActsAsTenant.with_tenant(@shop) do
      confirm(preview)
      assert_rejected(:reserved) { preview(new_code: "P01") }
      assert_rejected(:unchanged) { preview(new_code: "P02") }
      [ "-bad", "ÉTÉ", "A" * 101 ].each { |code| assert_rejected(:invalid) { preview(new_code: code) } }
      assert_rejected(:invalid) { preview(reason: "court") }
      assert_rejected(:invalid) { preview(reason: "a" * 501) }
      assert_rejected(:invalid) { preview(reason: "Motif avec \0 octet nul") }
      result = ProductCsvPrevalidator.call(file: csv("P01"), shop: @shop)
      assert_equal [ :retired ], result.errors.map(&:code)
      assert_equal [ :retired ], ProductCsvPrevalidator.call(file: csv("P01")).errors.map(&:code)
      assert ProductCsvPrevalidator.call(file: csv("P02"), shop: @shop).valid?
      assert ProductCsvPrevalidator.call(file: csv("NEW"), shop: @shop).valid?
      assert_raises(ProductImportWorkflow::Invalid) { ProductImportWorkflow.prepare!(file: csv("P01"), shop: @shop, actor: @owner) }
      assert_equal "P02", @product.reload.code
    end
  end

  test "a stale correction and a target reserved after preview refuse the entire operation" do
    ActsAsTenant.with_tenant(@shop) do
      stale = preview(new_code: "P03")
      confirm(preview)
      assert_rejected(:changed) { confirm(stale) }
      token = preview(new_code: "P03")
      Product.create!(name: "Raisin", code: "P03")
      assert_rejected(:reserved) { confirm(token) }
      assert_equal "P02", @product.reload.code
      assert_equal 1, ProductCodeCorrection.count
    end
  end

  test "a journal failure rolls back the product reservation and pending preview invalidation" do
    ActsAsTenant.with_tenant(@shop) do
      prepare_import
      token = preview
      failure = -> { raise ActiveRecord::RecordInvalid, self }
      ProductCodeCorrection.set_callback(:create, :before, failure)
      begin
        assert_raises(ActiveRecord::RecordInvalid) { confirm(token) }
      ensure
        ProductCodeCorrection.skip_callback(:create, :before, failure)
      end
      assert_equal "P01", @product.reload.code
      assert_equal [ "P01" ], ProductCodeReservation.where(product: @product).pluck(:code)
      assert_equal 1, ProductImportPreview.where(state: "pending").count
      assert_equal 0, ProductCodeCorrection.count
    end
  end

  test "a failure after pending preview deletion rolls back the deletion and the entire correction" do
    ActsAsTenant.with_tenant(@shop) do
      prepare_import
      token = preview
      failure = ->(event) do
        if event.payload[:sql].start_with?('DELETE FROM "product_import_previews"')
          raise ActiveRecord::StatementInvalid, "Synthetic preview deletion failure"
        end
      end
      ActiveSupport::Notifications.subscribed(failure, "sql.active_record") do
        assert_raises(ActiveRecord::StatementInvalid) { confirm(token) }
      end
      assert_equal "P01", @product.reload.code
      assert_equal [ "P01" ], ProductCodeReservation.where(product: @product).pluck(:code)
      assert_equal 1, ProductImportPreview.where(state: "pending").count
      assert_equal 0, ProductCodeCorrection.count
    end
  end

  test "the token works just before ten minutes and expires at the exact boundary including replay" do
    ActsAsTenant.with_tenant(@shop) do
      travel_to Time.current.change(usec: 0) do
        token = preview
        travel 10.minutes - 1.second
        confirm(token)
        assert_equal "P02", @product.reload.code
        travel 1.second
        assert_rejected(:unavailable) { confirm(token) }
        assert_equal 1, ProductCodeCorrection.count
      end
    end
  end

  test "correction invalidates other sessions pending previews but not another shops previews or reservations" do
    ActsAsTenant.with_tenant(@shop) do
      first_session = Current.session
      Current.session = @owner.sessions.create!
      prepare_import
      Current.session = first_session
      prepare_import
    end
    other_owner = users(:two)
    application = SellerApplication.create!(user: other_owner, status: "accepted")
    other_owner.update!(seller: true)
    other_shop = Shop.create!(user: other_owner, seller_application: application, name: "Autre ferme synthétique")
    session = Current.session
    Current.session = other_owner.sessions.create!
    other_preview = ActsAsTenant.with_tenant(other_shop) do
      Product.create!(name: "Autre pomme", code: "P01")
      ProductImportWorkflow.prepare!(file: csv, shop: other_shop, actor: other_owner)
    end
    Current.session = session
    ActsAsTenant.with_tenant(@shop) do
      confirm(preview)
      assert_empty ProductImportPreview.all
    end
    ActsAsTenant.with_tenant(other_shop) do
      assert_equal 1, ProductImportPreview.where(state: "pending", token_digest: Digest::SHA256.hexdigest(other_preview.fetch(:token))).count
      assert_equal "P01", Product.sole.code
      assert ProductCsvPrevalidator.call(file: csv, shop: other_shop).valid?
      assert_raises(Pundit::NotAuthorizedError) { ProductCsvPrevalidator.call(file: csv, shop: @shop) }
    end
  end

  private
    def preview(new_code: "P02", reason: "Correction de saisie")
      ProductCodeCorrectionWorkflow.preview!(product_id: @product.id, new_code:, reason:, shop: @shop, actor: @owner).fetch(:token)
    end

    def confirm(token, password: "password", product_id: @product.id)
      ProductCodeCorrectionWorkflow.confirm!(product_id:, token:, password:, shop: @shop, actor: @owner)
    end

    def assert_rejected(code, &block)
      error = assert_raises(ProductCodeCorrectionWorkflow::Invalid, &block)
      assert_equal code, error.code
    end

    def csv(code = "P01")
      StringIO.new("code;name;description;category;base_price;unit;minimum_quantity;quantity_step\n#{code};Pomme;;#{@category.name};4.50;kg;1;1\n")
    end

    def prepare_import
      ProductImportWorkflow.prepare!(file: csv, shop: @shop, actor: @owner).fetch(:token)
    end
end
