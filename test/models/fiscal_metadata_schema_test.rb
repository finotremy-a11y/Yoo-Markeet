require "test_helper"

class FiscalMetadataSchemaTest < ActiveSupport::TestCase
  setup do
    owner = users(:one)
    owner.update!(seller: true)
    application = SellerApplication.create!(user: owner, status: "accepted")
    shop = Shop.create!(user: owner, seller_application: application, name: "Synthetic shop")
    ActsAsTenant.with_tenant(shop) do
      @product = Product.create!(name: "Synthetic product")
      @rule = ProductPriceRule.create!(product: @product, created_by: owner, price_cents: 500)
      @point = FulfillmentPoint.create!(name: "Synthetic point", mode: "pickup", location: "Synthetic location")
      slot = @point.fulfillment_slots.create!(starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour,
        closes_at: 1.day.from_now, capacity: 10)
      @order = Order.create!(user: users(:two), fulfillment_slot: slot, submission_key: SecureRandom.uuid,
        summary_digest: "synthetic", summary: { "synthetic" => true }, subtotal_cents: 500, fee_cents: 0, total_cents: 500)
      @item = @order.order_items.create!(product: @product, quantity: 1, product_name: "Synthetic product",
        unit_code: "piece", minimum_quantity: 1, quantity_step: 1, unit_price_cents: 500,
        line_total_cents: 500, price_rule: {})
    end
  end

  test "legacy rows retain unknown fiscal metadata" do
    assert_nil @product.tax_rate_percent
    assert_nil @rule.price_basis
    assert_nil @rule.gross_unit_ht_cents
    assert_nil @rule.discount_unit_ht_cents
    assert_nil @rule.discount_percent
    assert_includes OrderPriceProposal.column_names, "new_price_rule"
    assert_nil @point.fee_price_basis
    assert_nil @item.tax_rate_percent
    assert_nil @item.price_basis
    assert_nil @order.fee_price_basis
    assert_equal 500, @order.total_cents
    assert_equal 500, @rule.price_cents
  end

  test "database rejects invalid discount metadata" do
    {
      gross_unit_ht_cents: [ -1, 2_147_483_648 ],
      discount_unit_ht_cents: [ -1, 2_147_483_648 ],
      discount_percent: [ BigDecimal("-0.0001"), BigDecimal("100.0001") ]
    }.each do |field, values|
      values.each { |value| assert_invalid_update(@rule, field => value) }
    end
    assert_invalid_update(@rule, gross_unit_ht_cents: 100, discount_unit_ht_cents: 50, discount_percent: BigDecimal("10"))
    assert_invalid_update(@rule, discount_unit_ht_cents: 51, gross_unit_ht_cents: 50)
    assert_invalid_update(@rule, discount_percent: BigDecimal("10"))

    @rule.update_columns(gross_unit_ht_cents: 100, discount_unit_ht_cents: 100)
    assert_equal [ 100, 100 ], @rule.reload.attributes.values_at("gross_unit_ht_cents", "discount_unit_ht_cents")
  end

  test "database rejects invalid tax rates and incompatible exemptions" do
    [ @product, @item ].each do |record|
      [ -1, 101 ].each { |rate| assert_invalid_update(record, tax_rate_percent: rate) }
      assert_invalid_update(record, tax_treatment: "invalid")
      assert_invalid_update(record, tax_treatment: "exempt", tax_rate_percent: BigDecimal("5.5"))
      record.update_columns(tax_treatment: "taxable", tax_rate_percent: BigDecimal("5.5000"))
      assert_equal BigDecimal("5.5"), record.reload.tax_rate_percent
    end
  end

  test "database rejects unknown price bases" do
    [ [ @rule, :price_basis ], [ @point, :fee_price_basis ],
      [ @item, :price_basis ], [ @order, :fee_price_basis ] ].each do |record, field|
      assert_invalid_update(record, field => "unknown")
      record.update_columns(field => "ttc")
      assert_equal "ttc", record.reload.public_send(field)
    end
  end

  test "fiscal rates are exact, in range, and compatible with the treatment" do
    ActsAsTenant.with_tenant(@product.shop) do
      [ @product, @item ].each do |record|
        [ 5.5, "5.50001", "-1", "101", "not a rate" ].each do |value|
          record.tax_rate_percent = value
          assert_not record.valid?, "Expected #{value.inspect} to be rejected"
          assert record.errors.of_kind?(:tax_rate_percent, :invalid)
        end
        record.tax_rate_percent = "5.5000"
        record.tax_treatment = "exempt"
        assert_not record.valid?
        assert record.errors.of_kind?(:tax_rate_percent, :invalid)
        record.tax_treatment = "taxable"
        assert record.valid?
        record.tax_rate_percent = BigDecimal("0")
        record.tax_treatment = "exempt"
        assert record.valid?
        record.tax_rate_percent = BigDecimal("100")
        record.tax_treatment = "taxable"
        assert record.valid?
        record.tax_treatment = "unknown"
        assert_not record.valid?
        assert record.errors.of_kind?(:tax_treatment, :inclusion)
        record.tax_rate_percent = nil
        record.tax_treatment = nil
        assert record.valid?
      end
    end
  end

  test "price bases receive application validation" do
    ActsAsTenant.with_tenant(@product.shop) do
      @product.update!(tax_rate_percent: BigDecimal("20"), tax_treatment: "taxable")
      [ [ @rule, :price_basis ], [ @point, :fee_price_basis ],
        [ @item, :price_basis ], [ @order, :fee_price_basis ] ].each do |record, field|
        record.public_send("#{field}=", "unknown")
        assert_not record.valid?
        assert record.errors.of_kind?(field, :inclusion)
        record.public_send("#{field}=", "ht")
        if record == @rule
          record.gross_unit_ht_cents = 500
        end
        assert record.valid?, record.errors.full_messages.inspect
      end
    end
  end

  private
    def assert_invalid_update(record, attributes)
      assert_raises(ActiveRecord::StatementInvalid) do
        ActiveRecord::Base.transaction(requires_new: true) { record.update_columns(attributes) }
      end
    end
end
