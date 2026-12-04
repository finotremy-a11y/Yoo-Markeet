require "test_helper"
require "stringio"

class BlockSixTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    @seller = users(:one)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @seller.update!(seller: true)
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Ferme bloc six")
    Current.session = @seller.sessions.create!
    ActsAsTenant.with_tenant(@shop) do
      @product = Product.create!(
        name: "Lentilles", unit: "unité à confirmer", unit_code: "kg",
        minimum_quantity: "0.500", quantity_step: "0.250", published: true
      )
    end
  end

  test "exact quantities enforce unit fractionality, precision, minimum, and step" do
    assert @product.order_quantity_valid?("0.750")
    assert @product.order_quantity_valid?("0,750")
    assert_not @product.order_quantity_valid?("0.700")
    assert_not @product.order_quantity_valid?("0.7501")
    assert_raises(ExactQuantity::Invalid) { ExactQuantity.parse(0.1) }
    assert_raises(ExactQuantity::Invalid) { ExactQuantity.parse("1,2.3") }
    assert_raises(ExactQuantity::Invalid) { ExactQuantity.parse("1.5", fractional: false) }
    assert_equal BigDecimal("1"), ExactQuantity.parse("1.000", fractional: false)
    assert_equal 325, ProductPricing.parse_price_cents("3,25")
    ActsAsTenant.with_tenant(@shop) do
      invalid_product = Product.new(name: "Zero", unit_code: "kg", minimum_quantity: "0.5", quantity_step: "0")
      assert_not invalid_product.valid?
    end
  end

  test "line totals round each exact quantity to cents with half cents rounded up" do
    assert_equal 100, ProductPricing.line_total_cents(price_cents: 100, quantity: "1.004")
    assert_equal 101, ProductPricing.line_total_cents(price_cents: 100, quantity: "1.005")
    assert_equal 101, ProductPricing.line_total_cents(price_cents: 100, quantity: "1.006")
    assert_equal 2, 2.times.sum { ProductPricing.line_total_cents(price_cents: 1, quantity: "0.5") }
    assert_equal 0, ProductPricing.line_total_cents(price_cents: 0, quantity: "0.500")

    assert_raises(ArgumentError) { ProductPricing.line_total_cents(price_cents: -1, quantity: "1") }
    assert_raises(ArgumentError) { ProductPricing.line_total_cents(price_cents: 1.0, quantity: "1") }
    assert_raises(ArgumentError) { ProductPricing.line_total_cents(price_cents: 1, quantity: "0") }
    assert_raises(ExactQuantity::Invalid) { ProductPricing.line_total_cents(price_cents: 1, quantity: "0.5001") }
  end

  test "replacing only the base price preserves customer and quantity prices" do
    ActsAsTenant.with_tenant(@shop) do
      ProductPricing.replace_rules!(product: @product, actor: @seller,
        values: { "base" => "2", "professional" => "1.5", "quantity" => "1",
                  "quantity_minimum_quantity" => "1" })
      retained = @product.price_rules.active.where.not(customer_type: nil).pluck(:id) +
        @product.price_rules.active.where.not(minimum_quantity: nil).pluck(:id)
      ProductPricing.replace_base!(product: @product, actor: @seller, value: "3,25")
      assert_equal 325, @product.price_rules.active.find_by!(customer_type: nil, minimum_quantity: nil).price_cents
      assert_equal retained.sort, @product.price_rules.active.where(id: retained).pluck(:id).sort
      assert_equal 1, @product.price_rules.where.not(superseded_at: nil).count
      assert_raises(ArgumentError) { ProductPricing.replace_base!(product: @product, actor: @seller, value: "-1") }
      assert_equal 325, @product.price_rules.active.find_by!(customer_type: nil, minimum_quantity: nil).price_cents
    end
  end

  test "unresolved legacy units remain visible but are not orderable" do
    ActsAsTenant.with_tenant(@shop) do
      legacy = Product.create!(name: "Produit historique", unit: "Unité")
      assert_equal "Unité", legacy.unit
      assert_nil legacy.unit_code
      assert_not legacy.orderable_configuration?
    end
    assert_equal "kg", UnitOfMeasure.normalize_legacy("kilogrammes")
    assert_nil UnitOfMeasure.normalize_legacy("Unité")
    assert_nil UnitOfMeasure.normalize_legacy("une mesure inconnue")
  end

  test "CSV imports preserve raw units and normalize only approved lexical matches" do
    csv = <<~CSV
      name,unit,minimum_quantity,quantity_step,base_price
      Lentilles importées,kilogrammes,"0,5","0,25","2,50"
      Produit ambigu,Unité,,,"1,00"
    CSV

    ActsAsTenant.with_tenant(@shop) do
      result = ProductCsvImporter.call(file: StringIO.new(csv), shop: @shop, actor: @seller)
      assert_equal 2, result.created_count
      assert_equal 1, result.unresolved_count
      mapped = Product.find_by!(name: "Lentilles importées")
      assert_equal "kilogrammes", mapped.unit
      assert_equal "kg", mapped.unit_code
      assert_equal BigDecimal("0.5"), mapped.minimum_quantity
      assert_equal 250, mapped.price_rules.active.sole.price_cents
      unresolved = Product.find_by!(name: "Produit ambigu")
      assert_equal "Unité", unresolved.unit
      assert_nil unresolved.unit_code
      assert_not unresolved.orderable_configuration?
    end
  end

  test "a CSV row failure rolls back the complete import" do
    csv = <<~CSV
      name,unit,minimum_quantity,quantity_step,base_price
      Produit valide,kg,0.5,0.25,2.50
      Produit invalide,kg,0.5,0,2.50
    CSV

    ActsAsTenant.with_tenant(@shop) do
      assert_raises(ProductCsvImporter::Invalid) do
        ProductCsvImporter.call(file: StringIO.new(csv), shop: @shop, actor: @seller)
      end
      assert_not Product.exists?(name: "Produit valide")
    end
  end

  test "CSV categories are optional exact global active names and imports create new private products" do
    category = ProductCategory.create!(name: "Légumes")
    csv = <<~CSV
      name,unit,base_price,category,minimum_quantity,quantity_step
      Lentilles,kg,2.50,  Légumes,1,1
      Sans catégorie,kg,1.00,,1,1
    CSV
    ActsAsTenant.with_tenant(@shop) do
      result = ProductCsvImporter.call(file: StringIO.new(csv), shop: @shop, actor: @seller)
      assert_equal 2, result.created_count
      products = Product.where(name: "Lentilles").order(:id).to_a
      assert_equal 2, products.size
      assert_nil products.first.product_category_id
      assert_equal category.id, products.last.product_category_id
      assert_nil products.last.category
      assert_not products.last.published?
      assert_nil Product.find_by!(name: "Sans catégorie").product_category_id
      assert_equal 250, products.last.price_rules.active.sole.price_cents
    end
  end

  test "unknown archived and nonexact CSV categories roll back products and prices for the entire lot" do
    category = ProductCategory.create!(name: "Fruits")
    ProductCategory.create!(name: "Ancienne", archived_at: Time.current)
    [ "Inconnue", "Ancienne", "fruits", "Fruit", "Fruits en trop" ].each do |invalid_name|
      csv = "name,unit,base_price,category,minimum_quantity,quantity_step\nCréation annulée,kg,2.50,Fruits,1,1\nRefusé,kg,1.00,#{invalid_name},1,1\n"
      ActsAsTenant.with_tenant(@shop) do
        assert_no_difference [ "Product.count", "ProductPriceRule.count", "ProductCategory.count" ] do
          error = assert_raises(ProductCsvImporter::Invalid) do
            ProductCsvImporter.call(file: StringIO.new(csv), shop: @shop, actor: @seller)
          end
          assert_match(/row 3/, error.message)
        end
        assert_not Product.exists?(name: "Création annulée")
        assert category.reload.archived_at.nil?
      end
    end
  end

  test "CSV import refuses a different tenant or selected shop and a revoked session without writes" do
    other_owner = users(:two)
    application = SellerApplication.create!(user: other_owner, status: "accepted")
    other_owner.update!(seller: true)
    other_shop = Shop.create!(user: other_owner, seller_application: application, name: "Autre ferme")
    csv = "name,unit,base_price,minimum_quantity,quantity_step\nInterdit,kg,2.50,1,1\n"
    ActsAsTenant.with_tenant(other_shop) do
      assert_no_difference "Product.count" do
        assert_raises(Pundit::NotAuthorizedError) do
          ProductCsvImporter.call(file: StringIO.new(csv), shop: @shop, actor: @seller)
        end
      end
    end
    ActsAsTenant.with_tenant(@shop) do
      Current.session.update!(selected_shop_id: other_shop.id, shop_context_version: 2)
      assert_no_difference [ "Product.count", "ProductPriceRule.count" ] do
        assert_raises(Pundit::NotAuthorizedError) do
          ProductCsvImporter.call(file: StringIO.new(csv), shop: @shop, actor: @seller)
        end
      end
      Current.session.update!(selected_shop_id: @shop.id)
      Current.session.destroy!
      assert_no_difference [ "Product.count", "ProductPriceRule.count" ] do
        assert_raises(Pundit::NotAuthorizedError) do
          ProductCsvImporter.call(file: StringIO.new(csv), shop: @shop, actor: @seller)
        end
      end
    end
  end

  test "price selection follows combined, customer, quantity, then base priority without combining" do
    ActsAsTenant.with_tenant(@shop) do
      ProductPricing.replace_rules!(
        product: @product, actor: @seller,
        values: {
          "base" => "10.00", "professional" => "8.00", "quantity" => "7.00",
          "quantity_minimum_quantity" => "2",
          "individual_quantity" => "6.00", "individual_quantity_minimum_quantity" => "3",
          "professional_quantity" => "5.00", "professional_quantity_minimum_quantity" => "2.5"
        }
      )

      assert_equal 500, @product.price_for(customer_type: "professional", quantity: "3").price_cents
      assert_equal 800, @product.price_for(customer_type: "professional", quantity: "2").price_cents
      assert_equal 700, @product.price_for(customer_type: "individual", quantity: "2").price_cents
      assert_equal 600, @product.price_for(customer_type: "individual", quantity: "3").price_cents
      assert_equal 1000, @product.price_for(customer_type: "individual", quantity: "1").price_cents
      assert_raises(ActiveRecord::RecordNotSaved) { @product.price_rules.active.first.update!(price_cents: 0) }

      ProductPricing.replace_rules!(product: @product, actor: @seller, values: { "base" => "11.00" })
      assert_equal 5, @product.price_rules.where.not(superseded_at: nil).count
    end
  end

  test "stock changes, reservation idempotency, allocation, and fulfillment are atomic and historized" do
    ActsAsTenant.with_tenant(@shop) do
      ProductPricing.replace_rules!(product: @product, actor: @seller, values: { "base" => "2.00" })
      ProductInventory.adjust!(product: @product, quantity: "5", movement_type: "receipt", reason: "Réception", actor: @seller)
      @product.unit_code = "g"
      assert_not @product.valid?
      assert_includes @product.errors.attribute_names, :unit_code
      @product.reload
      reservation = StockReservation.reserve!(product: @product, quantity: "3", idempotency_key: "commande-a", actor: @seller)
      assert_equal reservation.id, StockReservation.reserve!(product: @product, quantity: "3", idempotency_key: "commande-a", actor: @seller).id
      assert_raises(ActiveRecord::RecordNotSaved) { reservation.update!(quantity: 4) }
      reservation.reload

      assert_raises(ActiveRecord::RecordInvalid) do
        StockReservation.reserve!(product: @product, quantity: "3", idempotency_key: "commande-b", actor: @seller)
      end

      reservation.transition!(to: "allocated", actor: @seller)
      reservation.transition!(to: "fulfilled", actor: @seller)
      inventory = @product.inventory.reload
      assert_equal BigDecimal("2"), inventory.on_hand_quantity
      assert_equal BigDecimal("0"), inventory.reserved_quantity
      assert_equal BigDecimal("0"), inventory.allocated_quantity
      assert_equal %w[receipt reservation allocation fulfillment], @product.inventory.stock_movements.order(:id).pluck(:movement_type)
      assert_raises(ActiveRecord::RecordNotSaved) { @product.inventory.stock_movements.first.update!(reason: "modifié") }
    end
  end

  test "releasing a reservation or allocation restores availability only once and records the release" do
    ActsAsTenant.with_tenant(@shop) do
      ProductPricing.replace_rules!(product: @product, actor: @seller, values: { "base" => "2.00" })
      ProductInventory.adjust!(product: @product, quantity: "10", movement_type: "receipt", reason: "Réception", actor: @seller)
      reserved = StockReservation.reserve!(product: @product, quantity: "3", idempotency_key: "reserved", actor: @seller)
      allocated = StockReservation.reserve!(product: @product, quantity: "2", idempotency_key: "allocated", actor: @seller)
      allocated.transition!(to: "allocated", actor: @seller)
      inventory = @product.inventory.reload
      assert_equal BigDecimal("5"), inventory.available_quantity

      [ [ reserved, "3", "8", "0", "2" ], [ allocated, "2", "10", "0", "0" ] ].each do |reservation, quantity, available, remaining_reserved, remaining_allocated|
        reservation.transition!(to: "released", actor: @seller)
        inventory.reload
        assert_equal "released", reservation.reload.status
        assert_equal BigDecimal(available), inventory.available_quantity
        assert_equal BigDecimal("10"), inventory.on_hand_quantity
        assert_equal BigDecimal(remaining_reserved), inventory.reserved_quantity
        assert_equal BigDecimal(remaining_allocated), inventory.allocated_quantity
        release = reservation.stock_movements.where(movement_type: "release").sole
        assert_equal @seller, release.actor
        assert_equal @product, release.product
        assert_equal BigDecimal(quantity), release.quantity
        assert_equal BigDecimal("0"), release.on_hand_delta
        assert_equal "Reservation released", release.reason
        assert release.created_at.present?

        assert_raises(ArgumentError) { reservation.transition!(to: "released", actor: @seller) }
        assert_equal BigDecimal(available), inventory.reload.available_quantity
        assert_equal 1, reservation.stock_movements.where(movement_type: "release").count
      end
      assert_equal %w[receipt reservation reservation allocation release release], inventory.stock_movements.order(:id).pluck(:movement_type)
    end
  end

  test "a correction cannot lower physical stock below active commitments" do
    ActsAsTenant.with_tenant(@shop) do
      ProductPricing.replace_rules!(product: @product, actor: @seller, values: { "base" => "2.00" })
      ProductInventory.adjust!(product: @product, quantity: "5", movement_type: "receipt", reason: "Réception", actor: @seller)
      StockReservation.reserve!(product: @product, quantity: "3", idempotency_key: "commande-a", actor: @seller)
      assert_raises(ActiveRecord::RecordInvalid) do
        ProductInventory.adjust!(product: @product, quantity: "-3", movement_type: "correction", reason: "Inventaire", actor: @seller)
      end
      assert_equal BigDecimal("5"), @product.inventory.reload.on_hand_quantity
    end
  end

  test "crossing the configured available-stock threshold queues one notification" do
    ActsAsTenant.with_tenant(@shop) do
      ProductInventory.adjust!(product: @product, quantity: "5", movement_type: "receipt", reason: "Réception", actor: @seller)
      ProductInventory.configure_threshold!(product: @product, threshold: "2", actor: @seller)

      assert_difference "ServiceNotificationEvent.count", 1 do
        assert_enqueued_jobs 1, only: StockLowNotificationJob do
          ProductInventory.adjust!(product: @product, quantity: "-3", movement_type: "correction", reason: "Inventaire", actor: @seller)
        end
      end
      event = ServiceNotificationEvent.where(user: @seller, product_inventory: @product.inventory, kind: "stock_low").sole
      assert_equal "pending", event.email_status
      assert PersonalNotification.exists?(user: @seller, service_notification_event: event)
      assert_enqueued_with(job: StockLowNotificationJob, args: [ @shop.id, @product.inventory.id, event.id ])
    end
  end
end
