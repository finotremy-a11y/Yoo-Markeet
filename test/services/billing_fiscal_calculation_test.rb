require "test_helper"

class BillingFiscalCalculationTest < ActiveSupport::TestCase
  self.fixture_table_names = []

  def item(id:, price:, rate: "20", treatment: "taxable", reference: nil, basis: "ht", gross: price, discount: nil)
    fiscal = ProductPricing.fiscal_snapshot(price_cents: price, price_basis: basis, gross_unit_ht_cents: gross,
      discount_unit_ht_cents: discount, discount_percent: nil, tax_rate_percent: BigDecimal(rate),
      tax_treatment: treatment, tax_legal_reference: reference)
    { "id" => id, "quantity" => "1.0", "unit_code" => "kg", "unit_price_cents" => price,
      "line_total_cents" => price, "price_basis" => basis, "tax_rate_percent" => rate,
      "tax_treatment" => treatment, "tax_legal_reference" => reference, "price_rule" => { "fiscal" => fiscal } }
  end

  def snapshot(groups, fee: 0, fee_basis: "ht")
    deliveries = groups.each_with_index.map do |items, index|
      subtotal = items.sum { |line| line.fetch("line_total_cents") }
      { "note_id" => index + 1, "content" => { "items" => items, "subtotal_cents" => subtotal,
        "fee_cents" => fee, "fee_price_basis" => fee_basis, "total_cents" => subtotal + fee } }
    end
    subtotal = deliveries.sum { |delivery| delivery.fetch("content").fetch("subtotal_cents") }
    { "deliveries" => deliveries, "subtotal_cents" => subtotal, "fee_cents" => fee * deliveries.size,
      "total_cents" => subtotal + fee * deliveries.size }
  end

  test "rounds tax per rate and keeps separate zero rate qualifications" do
    lines = [ item(id: 1, price: 3), item(id: 2, price: 3),
      item(id: 3, price: 100, rate: "0", reference: "SYNTHETIC ZERO"),
      item(id: 4, price: 200, rate: "0", treatment: "exempt", reference: "SYNTHETIC EXEMPT") ]
    result = BillingFiscalCalculation.invoice!(snapshot([ lines ]))
    totals = result.fetch("totals")
    assert_equal 1, totals.fetch("tax_cents")
    assert_equal 2, totals.fetch("rates").size
    assert_equal %w[exempt taxable], totals.fetch("qualifications").select { |row| row.fetch("tax_rate_percent") == "0.0" }
      .map { |row| row.fetch("tax_treatment") }.sort
  end

  test "refuses grouping that creates a tax rounding discrepancy" do
    first = item(id: 1, price: 2)
    second = item(id: 2, price: 1)
    assert_raises(FiscalPreparationReconciliation::Mismatch) do
      BillingFiscalCalculation.invoice!(snapshot([ [ first ], [ second ] ]))
    end
  end

  test "rejects injected fiscal values and inconsistent declared totals" do
    original = BillingFiscalCalculation.invoice!(snapshot([ [ item(id: 1, price: 100) ] ])).fetch("lines").sole
      .merge("original_line_id" => 42)
    expected = { base_cents: 50, tax_cents: 10, total_cents: 60 }
    [ { original_line_id: 42, quantity: 0.5 }, { original_line_id: 42, quantity: "0.5", tax_rate_percent: "0" } ].each do |line|
      assert_raises(BillingFiscalCalculation::Invalid) do
        BillingFiscalCalculation.credit!(originals: [ original ], lines: [ line ], expected:)
      end
    end
    assert_raises(BillingFiscalCalculation::Invalid) do
      BillingFiscalCalculation.credit!(originals: [ original ], lines: [ { original_line_id: 42, quantity: "0.5" } ],
        expected: expected.merge(tax_cents: 11))
    end
  end

  test "retains distinct rate budgets and exact fractional five point five percent quantities" do
    multiple = BillingFiscalCalculation.invoice!(snapshot([ [ item(id: 1, price: 100, rate: "20"),
      item(id: 2, price: 100, rate: "10") ] ]))
    assert_equal [ "10.0", "20.0" ], multiple.fetch("totals").fetch("rates").map { |rate| rate.fetch("tax_rate_percent") }
    assert_equal 30, multiple.fetch("totals").fetch("tax_cents")

    original = item(id: 3, price: 211, gross: 200, rate: "5.5", basis: "ttc")
    original["quantity"] = "1.5"
    original["line_total_cents"] = 317
    invoice = BillingFiscalCalculation.invoice!(snapshot([ [ original ] ]))
    assert_equal 317, invoice.fetch("totals").fetch("total_cents")
    source = invoice.fetch("lines").sole.merge("original_line_id" => 3)
    first = BillingFiscalCalculation.credit!(originals: [ source ], lines: [ { original_line_id: 3, quantity: "0,500" } ],
      expected: { base_cents: 100, tax_cents: 6, total_cents: 106 })
    second = BillingFiscalCalculation.credit!(originals: [ source ], lines: [ { original_line_id: 3, quantity: "1" } ],
      expected: { base_cents: 200, tax_cents: 11, total_cents: 211 })
    assert_equal 317, first.dig("totals", "total_cents") + second.dig("totals", "total_cents")
  end

  test "allocates fees using net and gross bases but refuses unallocatable fees" do
    single = BillingFiscalCalculation.invoice!(snapshot([ [ item(id: 1, price: 0, rate: "5.5", gross: 100, discount: 100) ] ],
      fee: 100))
    assert_equal [ "5.5", "single_rate", 100 ],
      single.fetch("fees").sole.values_at("tax_rate_percent", "allocation_method", "base_cents")

    result = BillingFiscalCalculation.invoice!(snapshot([ [ item(id: 1, price: 100, rate: "5.5"),
      item(id: 2, price: 300, rate: "20") ] ], fee: 5))
    assert_equal [ 1, 4 ], result.fetch("fees").map { |fee| fee.fetch("base_cents") }
    assert_equal [ "net" ], result.fetch("fees").map { |fee| fee.fetch("allocation_method") }.uniq
    assert_equal 405, result.dig("totals", "base_cents")

    zero = [ item(id: 1, price: 0, rate: "5.5", gross: 100, discount: 100),
      item(id: 2, price: 0, rate: "10", gross: 300, discount: 300) ]
    gross = BillingFiscalCalculation.invoice!(snapshot([ zero ], fee: 5))
    assert_equal [ 1, 4 ], gross.fetch("fees").map { |fee| fee.fetch("base_cents") }
    assert_equal "gross", gross.fetch("fees").first.fetch("allocation_method")

    free = [ item(id: 1, price: 0, rate: "5.5", gross: 0, discount: 0),
      item(id: 2, price: 0, rate: "10", gross: 0, discount: 0) ]
    source = snapshot([ free ], fee: 100)
    original = source.deep_dup
    error = assert_raises(BillingFiscalCalculation::Invalid) { BillingFiscalCalculation.invoice!(source) }
    assert_equal :zero_fee_allocation_bases, error.code
    assert_equal original, source

    error = assert_raises(BillingFiscalCalculation::Invalid) do
      BillingFiscalCalculation.items!(items: free, fee_cents: 100, fee_basis: "ht")
    end
    assert_equal :zero_fee_allocation_bases, error.code
    fiscal = {
      "commercial_totals" => { "fee_cents" => 100 }, "currency" => "EUR",
      "fees" => [ { "item" => { "price_basis" => "ht" } } ],
      "lines" => free.map { |item| { "item" => item } }, "shop_id" => 1, "source_order_id" => 1, "totals" => {}
    }
    error = assert_raises(BillingB2cCreditWorkflow::Invalid) do
      BillingB2cCreditWorkflow.send(:verify_fiscal_snapshot!, fiscal)
    end
    assert_equal :invoice_fiscal_uncertain, error.code
    assert_equal :zero_fee_allocation_bases, error.cause.code
  end

  test "requires a justified explicit qualification for zero rate fees without altering the source" do
    original = snapshot([ [ item(id: 1, price: 100, rate: "0", treatment: "exempt", reference: "SYNTHETIC") ] ], fee: 10)
    frozen_source = original.deep_dup
    error = assert_raises(BillingFiscalCalculation::Invalid) { BillingFiscalCalculation.invoice!(original) }
    assert_equal :fee_qualification_required, error.code
    choice = { delivery_note_id: 1, tax_rate_percent: "0", tax_treatment: "exempt",
      tax_legal_reference: "SYNTHETIC", evidence_reference: "Synthetic evidence" }
    result = BillingFiscalCalculation.invoice!(original, fee_qualifications: [ choice ])
    assert_equal [ "explicit", "Synthetic evidence" ],
      result.fetch("fees").sole.values_at("qualification_origin", "evidence_reference")
    assert_equal frozen_source, original
    assert_raises(BillingFiscalCalculation::Invalid) do
      BillingFiscalCalculation.invoice!(original, fee_qualifications: [ choice.merge(evidence_reference: "") ])
    end
  end

  test "review fee requirements reflect frozen source qualifications without mutating it" do
    lines = [ item(id: 1, price: 100, rate: "0", treatment: "exempt", reference: "SYNTHETIC EXEMPT"),
      item(id: 2, price: 100, rate: "0", reference: "SYNTHETIC ZERO") ]
    source = snapshot([ lines ], fee: 10)
    original = source.deep_dup
    requirements = BillingFiscalCalculation.invoice_fee_requirements!(source)
    assert_equal 1, requirements.size
    assert_equal [ 1, "0.0" ], requirements.sole.values_at(:note_id, :rate)
    assert_equal [ "exempt", "taxable" ], requirements.sole.fetch(:qualifications).map { |q| q.fetch(:tax_treatment) }.sort
    choice = requirements.sole.fetch(:qualifications).first
    result = BillingFiscalCalculation.invoice!(source, fee_qualifications: [ {
      delivery_note_id: 1, tax_rate_percent: "0.0", tax_treatment: choice.fetch(:tax_treatment),
      tax_legal_reference: choice.fetch(:tax_legal_reference), evidence_reference: "Synthetic evidence"
    } ])
    assert_equal "explicit", result.fetch("fees").sole.fetch("qualification_origin")
    assert_equal original, source
    assert_empty BillingFiscalCalculation.invoice_fee_requirements!(snapshot([ lines ]))
  end

  test "blocks unknown fee bases and multiple-rate TTC fees" do
    lines = [ item(id: 1, price: 120, basis: "ttc", gross: 100),
      item(id: 2, price: 110, rate: "10", basis: "ttc", gross: 100) ]
    error = assert_raises(BillingFiscalCalculation::Invalid) do
      BillingFiscalCalculation.invoice!(snapshot([ lines ], fee: 120, fee_basis: "ttc"))
    end
    assert_equal :fee_ttc_multiple_rates_requires_split, error.code
    error = assert_raises(BillingFiscalCalculation::Invalid) do
      BillingFiscalCalculation.invoice!(snapshot([ [ lines.first ] ], fee: 120, fee_basis: nil))
    end
    assert_equal :missing_fee_basis, error.code
    incomplete = item(id: 3, price: 0, rate: "5.5", gross: 0)
    error = assert_raises(BillingFiscalCalculation::Invalid) do
      BillingFiscalCalculation.invoice!(snapshot([ [ incomplete ] ], fee: 10))
    end
    assert_equal :missing_zero_price_discount, error.code
  end

  test "calculates explicitly selected partial and total fee credits" do
    invoice = BillingFiscalCalculation.invoice!(snapshot([ [ item(id: 1, price: 120, basis: "ttc", gross: 100) ] ],
      fee: 120, fee_basis: "ttc"))
    original = invoice.fetch("fees").sole.merge("original_fee_id" => 9)
    first = BillingFiscalCalculation.credit!(originals: [], lines: [], original_fees: [ original ],
      fees: [ { original_fee_id: 9, commercial_cents: 60 } ], expected: { base_cents: 50, tax_cents: 10, total_cents: 60 })
    assert_equal 50, first.fetch("fees").sole.fetch("base_cents")
    total = BillingFiscalCalculation.credit!(originals: [], lines: [], original_fees: [ original ],
      fees: [ { original_fee_id: 9, commercial_cents: 120 } ], expected: { base_cents: 100, tax_cents: 20, total_cents: 120 })
    assert_equal 120, total.fetch("fees").sole.fetch("commercial_cents")
    assert_raises(BillingFiscalCalculation::Invalid) do
      BillingFiscalCalculation.credit!(originals: [], lines: [], original_fees: [ original ],
        fees: [ { original_fee_id: 10, commercial_cents: 60 } ], expected: { base_cents: 50, tax_cents: 10, total_cents: 60 })
    end
  end
end
