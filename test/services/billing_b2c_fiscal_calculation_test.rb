unless ENV["RAILS_ENV"] == "test" && ENV["BILLING_ISOLATED_TEST"] == "1" &&
    ENV["BILLING_B2C_FISCAL_CALCULATION_TEST"] == "1"
  raise "B2C fiscal tests require the explicit disposable isolated runner"
end
require_relative "../../config/environment"
require_relative "../../lib/billing_isolated_schema_guard"
BillingIsolatedSchemaGuard.verify!
require "test_helper"

class BillingB2cFiscalCalculationTest < ActiveSupport::TestCase
  self.fixture_table_names = []
  self.use_transactional_tests = false

  setup do
    @previous_environment = Rails.env
    @previous_billing_enabled = Rails.configuration.x.billing_enabled
    @previous_isolation_flag = ENV["BILLING_ISOLATED_TEST"]
    @previous_fiscal_flag = ENV[BillingB2cFiscalCalculation::FLAG]
    Rails.configuration.x.billing_enabled = true
    ENV["BILLING_ISOLATED_TEST"] = "1"
    ENV[BillingB2cFiscalCalculation::FLAG] = "1"
    BillingIsolatedSchemaGuard.verify!
    ActsAsTenant.current_tenant = Shop.new(id: 7)
  end

  teardown do
    Rails.env = @previous_environment
    Rails.configuration.x.billing_enabled = @previous_billing_enabled
    ENV["BILLING_ISOLATED_TEST"] = @previous_isolation_flag
    ENV[BillingB2cFiscalCalculation::FLAG] = @previous_fiscal_flag
    ActsAsTenant.current_tenant = nil
  end

  test "refuses outside the test environment before inspecting the order or issuing SQL" do
    %w[production development].each do |environment|
      Rails.env = environment
      assert_guard_refusal
    end
  end

  test "refuses without the billing feature and exact fiscal opt-in before inspecting the order" do
    Rails.configuration.x.billing_enabled = false
    assert_guard_refusal
    Rails.configuration.x.billing_enabled = true
    [ nil, "0", "true", "" ].each do |flag|
      ENV[BillingB2cFiscalCalculation::FLAG] = flag
      assert_guard_refusal
    end
  end

  test "refuses without the isolation flag before inspecting the order or issuing SQL" do
    [ nil, "0", "true", "" ].each do |flag|
      ENV["BILLING_ISOLATED_TEST"] = flag
      assert_guard_refusal
    end
  end

  test "refuses when the database isolation probe does not confirm isolation" do
    connection = ActiveRecord::Base.connection
    original = connection.method(:select_value)
    [ false, nil ].each do |result|
      connection.define_singleton_method(:select_value) { |*| result }
      assert_guard_refusal
    end
  ensure
    connection.define_singleton_method(:select_value, original) if original
  end

  test "uses real order items and current totals rather than the summary without mutating sources" do
    order = build_order(items: [ build_item(price: 120, basis: "ttc", gross: 100, quantity: "2.5") ],
      fee: 120, fee_basis: "ttc")
    order.summary = { "items" => [], "total_cents" => 1 }
    order.order_items.first.price_rule["unrelated"] = "not exported"
    order_fields = %w[id shop_id status summary subtotal_cents fee_cents total_cents fee_price_basis]
    original = [ order.slice(*order_fields).deep_dup, order.order_items.map { |item| item.attributes.deep_dup } ]

    result = BillingB2cFiscalCalculation.invoice!(order:)

    assert_equal [ 81, 7, "EUR" ], result.values_at("source_order_id", "shop_id", "currency")
    assert_equal({ "subtotal_cents" => 300, "fee_cents" => 120, "total_cents" => 420 }, result.fetch("commercial_totals"))
    assert_equal [ 350, 70, 420 ], result.fetch("totals").values_at("base_cents", "tax_cents", "total_cents")
    assert_equal [ 1, "2.5", 250, 300 ], result.fetch("lines").sole.values_at("source_item_id", "quantity", "base_cents", "commercial_cents")
    assert_equal [ 100, 120, "net" ], result.fetch("fees").sole.values_at("base_cents", "commercial_cents", "allocation_method")
    assert_equal [ "fiscal" ], result.dig("lines", 0, "item", "price_rule").keys
    assert_not result.fetch("lines").sole.key?("source_note_id")
    assert_not result.fetch("fees").sole.key?("source_note_id")
    assert_equal original, [ order.slice(*order_fields), order.order_items.map(&:attributes) ]

    result.dig("lines", 0, "item", "price_rule", "fiscal")["gross_unit_ht_cents"] = 999
    assert_equal 100, order.order_items.first.price_rule.dig("fiscal", "gross_unit_ht_cents")
    result.dig("lines", 0, "item", "product_name").replace("Changed")
    result.dig("fees", 0, "item", "price_basis").replace("ht")
    assert_equal "Synthetic product 1", order.order_items.first.product_name
    assert_equal "ttc", order.fee_price_basis
  end

  test "keeps exact fractional quantities and discounts at five point five percent" do
    order = build_order(items: [ build_item(price: 211, rate: "5.5", basis: "ttc", gross: 250,
      discount: 50, quantity: "1.5") ])
    result = BillingB2cFiscalCalculation.invoice!(order:)
    assert_equal [ 300, 17, 317 ], result.fetch("totals").values_at("base_cents", "tax_cents", "total_cents")
    assert_equal "1.5", result.fetch("lines").sole.fetch("quantity")

    percent = build_order(items: [ build_item(price: 108, basis: "ttc", gross: 100, percent: "10") ])
    assert_equal 90, BillingB2cFiscalCalculation.invoice!(order: percent).dig("totals", "base_cents")
  end

  test "rounds per rate and preserves distinct zero rate legal qualifications" do
    order = build_order(items: [ build_item(id: 1, price: 3), build_item(id: 2, price: 3),
      build_item(id: 3, price: 100, rate: "0", reference: "SYNTHETIC ZERO"),
      build_item(id: 4, price: 200, rate: "0", treatment: "exempt", reference: "SYNTHETIC EXEMPT") ])
    result = BillingB2cFiscalCalculation.invoice!(order:)
    assert_equal [ 306, 1, 307 ], result.fetch("totals").values_at("base_cents", "tax_cents", "total_cents")
    assert_equal [ "0.0", "20.0" ], result.dig("totals", "rates").map { |rate| rate.fetch("tax_rate_percent") }
    assert_equal 3, result.dig("totals", "qualifications").size
    assert_empty result.fetch("fees")
  end

  test "allocates multirate HT fees on net bases using existing rounding conventions" do
    order = build_order(items: [ build_item(id: 1, price: 100, rate: "5.5"),
      build_item(id: 2, price: 300) ], fee: 5)
    result = BillingB2cFiscalCalculation.invoice!(order:)
    assert_equal [ 1, 4 ], result.fetch("fees").map { |fee| fee.fetch("base_cents") }
    assert_equal [ 405, 67, 472 ], result.fetch("totals").values_at("base_cents", "tax_cents", "total_cents")
    assert_equal 405, result.dig("commercial_totals", "total_cents")
    assert_equal [ "net" ], result.fetch("fees").map { |fee| fee.fetch("allocation_method") }.uniq
  end

  test "handles fully discounted items and refuses unallocatable fees" do
    single = build_order(items: [ build_item(price: 0, rate: "5.5", gross: 100, discount: 100) ], fee: 100)
    result = BillingB2cFiscalCalculation.invoice!(order: single)
    assert_equal [ "single_rate", "5.5" ], result.fetch("fees").sole.values_at("allocation_method", "tax_rate_percent")

    gross = build_order(items: [ build_item(id: 1, price: 0, rate: "5.5", gross: 100, discount: 100),
      build_item(id: 2, price: 0, rate: "10", gross: 300, discount: 300) ], fee: 5)
    result = BillingB2cFiscalCalculation.invoice!(order: gross)
    assert_equal [ 1, 4 ], result.fetch("fees").map { |fee| fee.fetch("base_cents") }
    assert_equal [ "gross" ], result.fetch("fees").map { |fee| fee.fetch("allocation_method") }.uniq

    free = build_order(items: [ build_item(id: 1, price: 0, rate: "5.5", gross: 0, discount: 0),
      build_item(id: 2, price: 0, rate: "10", gross: 0, discount: 0) ], fee: 100)
    error = assert_raises(BillingB2cFiscalCalculation::Invalid) { BillingB2cFiscalCalculation.invoice!(order: free) }
    assert_equal :zero_fee_allocation_bases, error.code
  end

  test "requires evidence rather than guessing zero rate fee qualifications" do
    order = build_order(items: [ build_item(price: 100, rate: "0", treatment: "exempt", reference: "SYNTHETIC") ], fee: 10)
    assert_invalid :fee_qualification_required, order
  end

  test "rejects missing fee bases mixed bases and multirate TTC fees" do
    assert_invalid :missing_fee_basis, build_order(fee: 10, fee_basis: nil)
    assert_invalid :mixed_commercial_bases, build_order(fee: 120, fee_basis: "ttc")
    assert_invalid :mixed_commercial_bases, build_order(items: [
      build_item(id: 1), build_item(id: 2, price: 120, basis: "ttc", gross: 100)
    ])
    assert_invalid :fee_ttc_multiple_rates_requires_split, build_order(items: [
      build_item(id: 1, price: 120, basis: "ttc", gross: 100),
      build_item(id: 2, price: 110, rate: "10", basis: "ttc", gross: 100)
    ], fee: 120, fee_basis: "ttc")
  end

  test "refuses TTC line and rate grouping discrepancies without repairing cents" do
    assert_invalid :unreconstructible_ttc, build_order(items: [
      build_item(price: 120, basis: "ttc", gross: 100, quantity: "0.025")
    ])
    assert_invalid :accepted_total_mismatch, build_order(items: [
      build_item(id: 1, price: 4, basis: "ttc", gross: 3),
      build_item(id: 2, price: 4, basis: "ttc", gross: 3)
    ])
    assert_invalid :accepted_total_mismatch, build_order(items: [
      build_item(price: 4, basis: "ttc", gross: 3)
    ], fee: 4, fee_basis: "ttc")
  end

  test "refuses commercial mismatches and invalid amounts" do
    %i[subtotal_cents total_cents].each do |field|
      order = build_order
      order[field] += 1
      assert_invalid :commercial_mismatch, order
    end
    order = build_order
    order.fee_cents = -1
    assert_invalid :commercial_mismatch, order
    order = build_order
    order.order_items.first.line_total_cents = 101
    order.subtotal_cents = order.total_cents = 101
    assert_invalid :commercial_mismatch, order
  end

  test "refuses incomplete fiscal snapshots metadata units and discount rounding" do
    [
      ->(item) { item.price_rule = {} },
      ->(item) { item.price_basis = nil },
      ->(item) { item.tax_rate_percent = nil },
      ->(item) { item.tax_treatment = nil },
      ->(item) { item.unit_code = "unknown" },
      ->(item) { item.price_rule["fiscal"]["gross_unit_ht_cents"] = 100.0 },
      ->(item) { item.price_rule["fiscal"]["discount_percent"] = 1.0 },
      ->(item) { item.price_rule["fiscal"]["price_cents"] = 101 }
    ].each do |mutate|
      order = build_order
      mutate.call(order.order_items.first)
      assert_raises(BillingB2cFiscalCalculation::Invalid) { BillingB2cFiscalCalculation.invoice!(order:) }
    end
    assert_invalid :missing_zero_price_discount, build_order(items: [ build_item(price: 0) ])
    assert_invalid :discount_rounding_mismatch, build_order(items: [
      build_item(price: 1, gross: 2, discount: 1, quantity: "0.5")
    ])
    order = build_order
    order.order_items.first.quantity = BigDecimal("0")
    assert_invalid :invalid_quantity, order
    order = build_order(items: [ build_item(quantity: "0.5") ])
    order.order_items.first.unit_code = "piece"
    assert_invalid :incomplete_or_invalid_fiscal_source, order
    order = build_order(items: [ build_item(rate: "0", reference: "SYNTHETIC") ])
    order.order_items.first.tax_legal_reference = nil
    assert_invalid :incomplete_or_invalid_fiscal_source, order
  end

  test "rejects professional unfinished empty and cross-identity sources" do
    order = build_order
    order.professional_customer_id = 13
    assert_invalid :professional_order, order
    %w[submitted accepted preparing cancelled refused].each do |status|
      order = build_order
      order.status = status
      assert_invalid :order_unavailable, order
    end
    %w[ready in_delivery delivered].each do |status|
      order = build_order
      order.status = status
      assert_equal 120, BillingB2cFiscalCalculation.invoice!(order:).dig("totals", "total_cents")
    end
    assert_invalid :missing_items, build_order(items: [])
    %i[order_id shop_id id].each do |field|
      order = build_order
      order.order_items.first[field] = field == :id ? nil : 999
      assert_invalid :invalid_item_identity, order
    end
    assert_invalid :invalid_item_identity, build_order(items: [ build_item, build_item ])
    assert_invalid :invalid_order, nil
  end

  private
    def assert_guard_refusal
      order = Object.new
      order.define_singleton_method(:is_a?) { |_type| raise "Order inspected before guard refusal" }
      statements = []
      subscriber = ->(_name, _start, _finish, _id, payload) { statements << payload[:sql] }
      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
        assert_raises(BillingB2cFiscalCalculation::Unavailable) { BillingB2cFiscalCalculation.invoice!(order:) }
      end
      assert_empty statements
    end

    def build_item(id: 1, price: 100, rate: "20", treatment: "taxable", reference: nil,
        basis: "ht", gross: price, discount: nil, percent: nil, quantity: "1")
      rate = BigDecimal(rate)
      quantity = BigDecimal(quantity)
      fiscal = ProductPricing.fiscal_snapshot(price_cents: price, price_basis: basis, gross_unit_ht_cents: gross,
        discount_unit_ht_cents: discount, discount_percent: percent && BigDecimal(percent),
        tax_rate_percent: rate, tax_treatment: treatment, tax_legal_reference: reference)
      OrderItem.new(id:, order_id: 81, shop_id: 7, product_id: id, product_name: "Synthetic product #{id}",
        quantity:, unit_code: "kg", minimum_quantity: BigDecimal("0.001"), quantity_step: BigDecimal("0.001"),
        unit_price_cents: price, line_total_cents: ProductPricing.line_total_cents(price_cents: price, quantity:),
        price_basis: basis, tax_rate_percent: rate, tax_treatment: treatment, tax_legal_reference: reference,
        price_rule: { "fiscal" => fiscal })
    end

    def build_order(items: [ build_item ], fee: 0, fee_basis: "ht")
      subtotal = items.sum(&:line_total_cents)
      Order.new(id: 81, shop_id: 7, status: "delivered", subtotal_cents: subtotal,
        fee_cents: fee, fee_price_basis: fee_basis, total_cents: subtotal + fee).tap do |order|
        order.association(:order_items).target = items
        order.association(:order_items).loaded!
      end
    end

    def assert_invalid(code, order)
      error = assert_raises(BillingB2cFiscalCalculation::Invalid) { BillingB2cFiscalCalculation.invoice!(order:) }
      assert_equal code, error.code
    end
end
