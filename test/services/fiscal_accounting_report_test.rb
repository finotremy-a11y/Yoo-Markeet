require "test_helper"

class FiscalAccountingReportTest < ActiveSupport::TestCase
  def document
    {
      issuer_id: "VENDEUR_EXEMPLE", client_id: "00123", type_piece: "bon_livraison",
      piece_id: "BL-001", piece_number: "BL/2026/001", version: 1, status: "delivered",
      origin_id: nil, issue_date: nil, due_date: nil, delivery_date: Date.new(2026, 12, 10),
      period_start: nil, period_end: nil, currency: "EUR", sources: [
        { type: "commande", id: 42, date: Date.new(2026, 12, 9) }
      ],
      rates: [
        { tax_rate_percent: BigDecimal("5.5"), products_ht_cents: 1_200, discount_ht_cents: 100,
          fee_ht_cents: 50, total_ht_cents: 1_250, tax_cents: 69, total_ttc_cents: 1_319 },
        { tax_rate_percent: BigDecimal("20"), products_ht_cents: 200, discount_ht_cents: nil,
          fee_ht_cents: 0, total_ht_cents: 200, tax_cents: 40, total_ttc_cents: 240 }
      ]
    }
  end

  test "serializes stable document and source rows with exact headers and formats" do
    result = FiscalAccountingReport.send(:call, documents: [ document ])
    main = CSV.parse(result.documents_csv, col_sep: ";")
    assert_equal FiscalAccountingReport::DOCUMENT_COLUMNS, main.first
    assert_equal 3, main.length
    assert_equal [
      "'VENDEUR_EXEMPLE", "'00123", "bon_livraison", "'BL-001", "'BL/2026/001", "1",
      "delivered", "", "", "", "2026-12-10", "", "", "EUR", "5,5", "12,00", "1,00",
      "0,50", "12,50", "0,69", "13,19"
    ], main.second
    assert_equal "20", main.third[14]

    sources = CSV.parse(result.sources_csv, col_sep: ";")
    assert_equal FiscalAccountingReport::SOURCE_COLUMNS, sources.first
    assert_equal [ "'VENDEUR_EXEMPLE", "bon_livraison", "'BL-001", "1", "commande", "'42", "2026-12-09" ],
      sources.second
  end

  test "protects spreadsheet formulas while preserving textual identifiers" do
    unsafe = document.merge(status: "=HYPERLINK(\"https://example.invalid\")")
    row = CSV.parse(FiscalAccountingReport.send(:call, documents: [ unsafe ]).documents_csv, col_sep: ";").second
    assert_equal "'=HYPERLINK(\"https://example.invalid\")", row[6]
    assert_equal "'00123", row[1]
  end

  test "rejects duplicate document-rate keys and conflicting contents" do
    report = document
    assert_raises(FiscalAccountingReport::Duplicate) do
      FiscalAccountingReport.send(:call, documents: [ report, report.deep_dup ])
    end
    changed = report.deep_dup
    changed[:rates][0][:products_ht_cents] += 20
    changed[:rates][0][:total_ht_cents] += 20
    changed[:rates][0][:tax_cents] += 1
    changed[:rates][0][:total_ttc_cents] += 21
    assert_raises(FiscalAccountingReport::Conflict) do
      FiscalAccountingReport.send(:call, documents: [ report, changed ])
    end
  end

  test "requires a linked origin and signed negative amounts for credit notes" do
    credit = document.merge(type_piece: "avoir", origin_id: "FACT-001")
    credit[:rates] = credit[:rates].map do |rate|
      rate.transform_values { |value| value.is_a?(Integer) ? -value : value }
    end
    assert_equal 2, CSV.parse(FiscalAccountingReport.send(:call, documents: [ credit ]).documents_csv, col_sep: ";").length - 1
    assert_raises(FiscalAccountingReport::Invalid) do
      FiscalAccountingReport.send(:call, documents: [ document.merge(type_piece: "avoir") ])
    end
    assert_raises(FiscalAccountingReport::Invalid) do
      FiscalAccountingReport.send(:call, documents: [ document.merge(type_piece: "avoir", origin_id: "FACT-001") ])
    end
  end

  test "refuses unknown or inconsistent financial rows" do
    invalid = document
    invalid[:rates][0][:tax_cents] += 1
    assert_raises(FiscalAccountingReport::Invalid) { FiscalAccountingReport.send(:call, documents: [ invalid ]) }
    assert_raises(FiscalAccountingReport::Invalid) { FiscalAccountingReport.send(:call, documents: []) }
  end

  test "rejects cumulative TTC rounding differences without changing the agreed amount" do
    fiscal = ProductPricing.fiscal_snapshot(price_cents: 4, price_basis: "ttc",
      gross_unit_ht_cents: 3, discount_unit_ht_cents: nil, discount_percent: nil,
      tax_rate_percent: BigDecimal("20"), tax_treatment: "taxable", tax_legal_reference: nil)
    items = [ 1, 2 ].map do |id|
      { "id" => id, "quantity" => "1", "unit_price_cents" => 4, "line_total_cents" => 4,
        "price_basis" => "ttc", "tax_rate_percent" => "20.0", "tax_treatment" => "taxable",
        "price_rule" => { "fiscal" => fiscal } }
    end
    error = assert_raises(FiscalAccountingReport::Mismatch) do
      FiscalAccountingReport.send(:fiscal_data, items:, fee_cents: 0, fee_price_basis: nil,
        subtotal_cents: 8, total_cents: 8, piece_id: 42)
    end
    assert_equal [ :fiscal_total_cents, 8, 7, -1 ], [ error.field, error.expected, error.actual, error.difference ]
  end

  test "rejects mixed commercial bases and inconsistent stored totals" do
    fiscal = ProductPricing.fiscal_snapshot(price_cents: 100, price_basis: "ht",
      gross_unit_ht_cents: 100, discount_unit_ht_cents: nil, discount_percent: nil,
      tax_rate_percent: BigDecimal("20"), tax_treatment: "taxable", tax_legal_reference: nil)
    item = { "id" => 1, "quantity" => "1", "unit_price_cents" => 100, "line_total_cents" => 100,
      "price_basis" => "ht", "tax_rate_percent" => "20.0", "tax_treatment" => "taxable",
      "price_rule" => { "fiscal" => fiscal } }
    error = assert_raises(FiscalAccountingReport::Invalid) do
      FiscalAccountingReport.send(:fiscal_data, items: [ item ], fee_cents: 12, fee_price_basis: "ttc",
        subtotal_cents: 100, total_cents: 112, piece_id: 42)
    end
    assert_equal :mixed_commercial_bases, error.code
    error = assert_raises(FiscalAccountingReport::Mismatch) do
      FiscalAccountingReport.send(:fiscal_data, items: [ item ], fee_cents: 0, fee_price_basis: nil,
        subtotal_cents: 101, total_cents: 101, piece_id: 42)
    end
    assert_equal [ :subtotal_cents, 100, 101 ], [ error.field, error.expected, error.actual ]
  end

  test "refuses unallocatable fees during commercial validation and confirmation" do
    items = %w[5.5 10].each_with_index.map do |rate, index|
      fiscal = ProductPricing.fiscal_snapshot(price_cents: 0, price_basis: "ht",
        gross_unit_ht_cents: 0, discount_unit_ht_cents: 0, discount_percent: nil,
        tax_rate_percent: BigDecimal(rate), tax_treatment: "taxable", tax_legal_reference: nil)
      { "product_id" => index + 1, "quantity" => "1", "unit_price_cents" => 0, "line_total_cents" => 0,
        "price_basis" => "ht", "tax_rate_percent" => BigDecimal(rate).to_s("F"),
        "tax_treatment" => "taxable", "price_rule" => { "fiscal" => fiscal } }
    end
    summary = { "items" => items, "subtotal_cents" => 0, "fee_cents" => 100,
      "fee_price_basis" => "ht", "total_cents" => 100 }

    [ :validate_commercial_summary!, :confirmation ].each do |method|
      error = assert_raises(FiscalAccountingReport::Invalid) { FiscalAccountingReport.public_send(method, summary:) }
      assert_equal :zero_fee_allocation_bases, error.code
    end
  end

  test "rejects TTC differences by rate even when they cancel in the document total" do
    items = [ [ 4, 3, "20" ], [ 4, 3, "20" ], [ 9, 9, "5.5" ], [ 9, 9, "5.5" ] ]
      .each_with_index.map do |(price, gross, rate), index|
        fiscal = ProductPricing.fiscal_snapshot(price_cents: price, price_basis: "ttc",
          gross_unit_ht_cents: gross, discount_unit_ht_cents: nil, discount_percent: nil,
          tax_rate_percent: BigDecimal(rate), tax_treatment: "taxable", tax_legal_reference: nil)
        { "id" => index + 1, "quantity" => "1", "unit_price_cents" => price, "line_total_cents" => price,
          "price_basis" => "ttc", "tax_rate_percent" => BigDecimal(rate).to_s("F"),
          "tax_treatment" => "taxable", "price_rule" => { "fiscal" => fiscal } }
      end
    error = assert_raises(FiscalAccountingReport::Mismatch) do
      FiscalAccountingReport.send(:fiscal_data, items:, fee_cents: 0, fee_price_basis: nil,
        subtotal_cents: 26, total_cents: 26, piece_id: 42)
    end
    assert_equal [ :fiscal_total_cents, 18, 19, 1 ], [ error.field, error.expected, error.actual, error.difference ]
  end
end
