require "test_helper"
require "stringio"

class ProductImportWorkflowTest < ActiveSupport::TestCase
  setup do
    @previous_setting = Rails.configuration.x.product_import_preview_enabled
    Rails.configuration.x.product_import_preview_enabled = true
    @owner = users(:one)
    application = SellerApplication.create!(user: @owner, status: "accepted")
    @owner.update!(seller: true)
    @shop = Shop.create!(user: @owner, seller_application: application, name: "Ferme")
    @session = @owner.sessions.create!
    Current.session = @session
    ProductCategory.create!(name: "Fruits")
  end

  teardown do
    Rails.configuration.x.product_import_preview_enabled = @previous_setting
    Current.reset
  end

  test "preview is read only until confirmation and a replay returns the same receipt" do
    ActsAsTenant.with_tenant(@shop) do
      product = Product.create!(name: "Ancien", code: "A", unit: "Unité historique", unit_code: "kg", minimum_quantity: 1, quantity_step: 1)
      ProductPricing.replace_rules!(product: product, actor: @owner, values: { "base" => "2", "professional" => "1" })
      preview = ProductImportWorkflow.prepare!(file: csv([ "A", "B" ]), shop: @shop, actor: @owner)
      assert_equal "Ancien", product.reload.name
      assert_equal 1, Product.count
      assert_equal [ 1, 1 ], ProductImportWorkflow.confirm!(token: preview[:token], shop: @shop, actor: @owner)
      assert_equal "Produit A", product.reload.name
      assert_equal "Unité historique", product.unit
      assert_equal 300, product.price_rules.active.find_by!(customer_type: nil, minimum_quantity: nil).price_cents
      assert_equal 100, product.price_rules.active.find_by!(customer_type: "professional").price_cents
      assert_not Product.find_by!(code: "B").published?
      assert_equal [ 1, 1 ], ProductImportWorkflow.confirm!(token: preview[:token], shop: @shop, actor: @owner)
      assert_equal 2, Product.count
    end
  end

  test "every page must be visited and expired previews are refused" do
    ActsAsTenant.with_tenant(@shop) do
      preview = ProductImportWorkflow.prepare!(file: csv((1..41).map(&:to_s)), shop: @shop, actor: @owner)
      assert_equal 3, preview[:pages]
      assert_raises(ProductImportWorkflow::Unavailable) do
        ProductImportWorkflow.confirm!(token: preview[:token], shop: @shop, actor: @owner)
      end
      assert_raises(ProductImportWorkflow::Unavailable) do
        ProductImportWorkflow.review!(token: preview[:token], page: "3", shop: @shop, actor: @owner)
      end
      ProductImportWorkflow.review!(token: preview[:token], page: "2", shop: @shop, actor: @owner)
      ProductImportWorkflow.review!(token: preview[:token], page: "3", shop: @shop, actor: @owner)
      travel 31.minutes do
        assert_raises(ProductImportWorkflow::Unavailable) do
          ProductImportWorkflow.confirm!(token: preview[:token], shop: @shop, actor: @owner)
        end
      end
      assert_equal 0, Product.count
    end
  end

  test "product changes and invalid rows reject the entire batch" do
    ActsAsTenant.with_tenant(@shop) do
      product = Product.create!(name: "Ancien", code: "A")
      preview = ProductImportWorkflow.prepare!(file: csv([ "A", "B" ]), shop: @shop, actor: @owner)
      product.update!(name: "Entretemps")
      assert_raises(ProductImportWorkflow::Changed) do
        ProductImportWorkflow.confirm!(token: preview[:token], shop: @shop, actor: @owner)
      end
      assert_equal "Entretemps", product.reload.name
      assert_not Product.exists?(code: "B")
      assert_raises(ProductImportWorkflow::Invalid) do
        ProductImportWorkflow.prepare!(file: csv([ "A", "A" ]), shop: @shop, actor: @owner)
      end
    end
  end

  test "changes to stock prices categories or newly created codes invalidate the entire batch" do
    ActsAsTenant.with_tenant(@shop) do
      product = Product.create!(name: "Ancien", code: "A", unit_code: "kg", minimum_quantity: 1, quantity_step: 1)
      inventory = ProductInventory.create!(product: product, on_hand_quantity: 5)
      ProductPricing.replace_rules!(product: product, actor: @owner, values: { "base" => "2" })
      changes = [
        -> { inventory.update!(on_hand_quantity: 6) },
        -> { ProductPricing.replace_rules!(product: product, actor: @owner, values: { "base" => "4" }) },
        -> { ProductCategory.find_by!(name: "Fruits").update!(archived_at: Time.current) },
        -> { Product.create!(name: "Concurrent", code: "B") }
      ]
      changes.each do |change|
        preview = ProductImportWorkflow.prepare!(file: csv([ "A", "B" ]), shop: @shop, actor: @owner)
        change.call
        assert_raises(ProductImportWorkflow::Changed) do
          ProductImportWorkflow.confirm!(token: preview[:token], shop: @shop, actor: @owner)
        end
        assert_equal "Ancien", product.reload.name
        assert_equal 1, Product.where(code: "B").count if Product.exists?(code: "B")
        ProductCategory.find_by!(name: "Fruits").update!(archived_at: nil)
      end
    end
  end

  test "a failure after the first row rolls back products prices and receipt" do
    ActsAsTenant.with_tenant(@shop) do
      preview = ProductImportWorkflow.prepare!(file: csv([ "A", "B" ]), shop: @shop, actor: @owner)
      inserts = 0
      subscriber = lambda do |_name, _start, _finish, _id, payload|
        next unless payload[:sql].match?(/\A\s*INSERT INTO "products"/)

        inserts += 1
        raise ActiveRecord::RecordInvalid, Product.new if inserts == 2
      end
      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
        assert_raises(ProductImportWorkflow::Changed) do
          ProductImportWorkflow.confirm!(token: preview[:token], shop: @shop, actor: @owner)
        end
      end
      assert_empty Product.all
      assert_empty ProductPriceRule.all
      assert_equal "pending", ProductImportPreview.sole.state
    end
  end

  test "preview reports each existing product incompatible with a proposed unit" do
    ActsAsTenant.with_tenant(@shop) do
      %w[A B].each do |code|
        product = Product.create!(name: code, code: code, unit_code: "piece", minimum_quantity: 1, quantity_step: 1)
        ProductInventory.create!(product: product, on_hand_quantity: 1)
      end
      error = assert_raises(ProductImportWorkflow::Invalid) do
        ProductImportWorkflow.prepare!(file: csv(%w[A B]), shop: @shop, actor: @owner)
      end
      assert_equal [ 2, 3 ], error.errors.map(&:row)
      assert_equal %i[product_invalid product_invalid], error.errors.map(&:code)
      assert_empty ProductImportPreview.all
    end
  end

  test "the receipt expires and cannot trigger another import" do
    ActsAsTenant.with_tenant(@shop) do
      preview = ProductImportWorkflow.prepare!(file: csv([ "A" ]), shop: @shop, actor: @owner)
      assert_equal [ 1, 0 ], ProductImportWorkflow.confirm!(token: preview[:token], shop: @shop, actor: @owner)
      travel_to ProductImportPreview.sole.receipt_expires_at, with_usec: true do
        assert_raises(ProductImportWorkflow::Unavailable) do
          ProductImportWorkflow.confirm!(token: preview[:token], shop: @shop, actor: @owner)
        end
      end
      assert_equal 1, Product.count
    end
  end

  test "a restored pending snapshot is discarded before the import is reopened" do
    ActsAsTenant.with_tenant(@shop) do
      preview = ProductImportWorkflow.prepare!(file: csv([ "A" ]), shop: @shop, actor: @owner)
      saved_snapshot = ProductImportPreview.sole.dup
      assert_equal [ 1, 0 ], ProductImportWorkflow.confirm!(token: preview[:token], shop: @shop, actor: @owner)
      ProductImportPreview.delete_all
      saved_snapshot.save!
      Rails.configuration.x.product_import_preview_enabled = false
      assert_equal 1, ProductImportPreviewCleanupJob.discard_after_restore!
      Rails.configuration.x.product_import_preview_enabled = true
      assert_raises(ProductImportWorkflow::Unavailable) do
        ProductImportWorkflow.confirm!(token: preview[:token], shop: @shop, actor: @owner)
      end
      assert_equal 1, Product.count
    end
  end

  private
    def csv(codes)
      content = CSV.generate(col_sep: ";") do |file|
        file << ProductCsvPrevalidator::HEADERS
        codes.each { |code| file << [ code, "Produit #{code}", "", "Fruits", "3", "kg", "1", "1" ] }
      end
      StringIO.new(content)
    end
end
