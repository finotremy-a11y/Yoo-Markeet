require_relative "billing_workflow_test"

class BillingDocumentPdfV4Test < BillingWorkflowFixtures
  test "v4 pdf displays frozen multiple rates and the credit's own tax" do
    scenario = build_scenario(price: 100, gross: 100, rate: "20", second_rate: "5.5", basis: "ht")
    invoice = issue(scenario)
    lines = context(scenario) { invoice.billing_invoice_lines.order(:id).to_a }
    credit_document = credit(invoice:, lines: [ { original_line_id: lines.last.id, quantity: "1" } ],
      expected: { base_cents: 100, tax_cents: 6, total_cents: 106 }, scenario:)
    invoice_snapshot = [ invoice.fiscal_snapshot.deep_dup, invoice.legal_snapshot.deep_dup ]
    credit_snapshot = [ credit_document.fiscal_snapshot.deep_dup, credit_document.legal_snapshot.deep_dup ]
    invoice_text = pdf_text(scenario, invoice)
    credit_text = pdf_text(scenario, credit_document)

    assert_includes invoice_text, "TVA 20,0 % : base 2,00 € · taxe 0,40 €"
    assert_includes invoice_text, "TVA 5,5 % : base 1,00 € · taxe 0,06 €"
    assert_includes credit_text, "Montant de TVA rectifié : 0,06 €"
    assert_includes credit_text, "Net à déduire TTC : 1,06 €"
    assert_includes credit_text, "Modalité envisagée : imputation sur la facture d’origine"
    assert_includes credit_text, "Total TVA : 0,40 €"
    assert_includes credit_text, "Ces montants ne constituent pas un solde de paiement."
    assert_not_includes credit_text, "Net de taxe"
    assert_equal invoice_snapshot, context(scenario) { invoice.reload; [ invoice.fiscal_snapshot, invoice.legal_snapshot ] }
    assert_equal credit_snapshot, context(scenario) { credit_document.reload; [ credit_document.fiscal_snapshot, credit_document.legal_snapshot ] }
  end

  test "v4 pdf keeps numerical cells on one line without overlapping" do
    scenario = build_scenario(price: 100, gross: 100, basis: "ht", two_notes: false)
    invoice = issue(scenario)
    synthetic = invoice.dup
    synthetic.fiscal_snapshot = invoice.fiscal_snapshot.deep_dup
    line = synthetic.fiscal_snapshot.fetch("lines").first
    line.fetch("item").fetch("price_rule").fetch("fiscal")["gross_unit_ht_cents"] = 12_345_678
    line["base_cents"] = 23_456_789
    line["commercial_cents"] = 34_567_890
    renderer = BillingDocumentPdf.send(:new, document: synthetic, invoice: synthetic)
    reader = PDF::Reader.new(StringIO.new(renderer.render.pdf))
    runs = reader.pages.flat_map do |page|
      receiver = PDF::Reader::PageTextReceiver.new
      page.walk(receiver)
      receiver.runs
    end
    amounts = [ "123456,78 €", "234567,89 €", "345678,90 € HT" ].map do |value|
      runs.find { |run| run.text.include?(value) } || flunk("Missing unbroken numeric cell #{value}")
    end
    assert amounts.all? { |run| (run.y - amounts.first.y).abs < 0.1 }
    amounts.sort_by(&:x).each_cons(2) { |left, right| assert_operator left.endx, :<=, right.x }
    assert amounts.all? { |run| run.font_size >= 8 }

    line.fetch("item").fetch("price_rule").fetch("fiscal")["gross_unit_ht_cents"] = 10**100
    assert_raises(BillingDocumentPdf::RowTooLarge) { renderer.render }
  end

  test "v4 pdf fee labels preserve declared nature and each frozen allocation" do
    scenario = build_scenario(price: 100, gross: 100, fee: 120, basis: "ht", two_notes: false)
    invoice = issue(scenario)
    synthetic = invoice.dup
    synthetic.fiscal_snapshot = invoice.fiscal_snapshot.deep_dup
    fee = synthetic.fiscal_snapshot.fetch("fees").sole
    synthetic.fiscal_snapshot["fees"] = [ fee.merge("base_cents" => 40, "commercial_cents" => 40),
      fee.merge("base_cents" => 80, "commercial_cents" => 80, "tax_rate_percent" => "5.5") ]
    renderer = BillingDocumentPdf.send(:new, document: synthetic, invoice: synthetic)
    rows = renderer.send(:rows_by_note).values.flatten(1).select { |row| row.first.include?("frais accessoires") }
    assert_equal [ "Synthétiques — frais accessoires", "Synthétiques — frais accessoires" ], rows.map(&:first)
    assert_equal [ [ "0,40 €", "1", "0,40 €" ], [ "0,80 €", "1", "0,80 €" ] ],
      rows.map { |row| row.values_at(1, 2, 4) }
    assert rows.none? { |row| row.first.downcase.include?("livraison") }

    synthetic.legal_snapshot = invoice.legal_snapshot.deep_dup
    synthetic.legal_snapshot.fetch("operation").fetch("deliveries").first.fetch("fee")["description"] = "Frais accessoires déclarés"
    assert_equal "Frais accessoires déclarés", renderer.send(:rows_by_note).values.flatten(1).last.first
  end

  test "v4 pdf displays the same absence of discount for nil and zero" do
    scenario = build_scenario(price: 100, gross: 100, basis: "ht", two_notes: false)
    invoice = issue(scenario)
    synthetic = invoice.dup
    synthetic.fiscal_snapshot = invoice.fiscal_snapshot.deep_dup
    fiscal_price = synthetic.fiscal_snapshot.fetch("lines").first.fetch("item").fetch("price_rule").fetch("fiscal")
    renderer = BillingDocumentPdf.send(:new, document: synthetic, invoice: synthetic)
    [ [ nil, nil ], [ 0, nil ], [ nil, "0.00" ] ].each do |unit, percent|
      fiscal_price["discount_unit_ht_cents"] = unit
      fiscal_price["discount_percent"] = percent
      assert_equal "—", renderer.send(:rows_by_note).values.flatten(1).first.fetch(3)
    end
    fiscal_price["discount_unit_ht_cents"] = 25
    fiscal_price["discount_percent"] = nil
    assert_equal "0,25 € / kg", renderer.send(:rows_by_note).values.flatten(1).first.fetch(3)
    fiscal_price["discount_unit_ht_cents"] = nil
    fiscal_price["discount_percent"] = "1.5"
    assert_equal "1,5 %", renderer.send(:rows_by_note).values.flatten(1).first.fetch(3)
  end

  test "v4 pdf keeps quantities and absent discounts on each multipage row" do
    scenario = build_scenario(price: 100, gross: 100, basis: "ht", two_notes: false, extra_lines: 60)
    invoice = issue(scenario)
    reader = context(scenario) { PDF::Reader.new(StringIO.new(BillingDocumentPdf.render(document: invoice).pdf)) }
    assert_operator reader.page_count, :>, 1

    article_count = 0
    reader.pages.each do |page|
      receiver = PDF::Reader::PageTextReceiver.new
      page.walk(receiver)
      articles = receiver.runs.select { |run| run.text.match?(/\AArticle synthétique \d+\z/) }
      articles.each do |article|
        row = receiver.runs.select { |run| (run.y - article.y).abs < 0.1 }
        quantity = row.find { |run| run.text == "1\u00a0kg" }
        discount = row.find { |run| run.text == "—" }
        assert quantity, "Quantity and unit must remain together"
        assert discount, "Absent discount must be an em dash"
        assert_operator article.endx, :<, quantity.x
        assert_operator quantity.endx, :<, discount.x
      end
      article_count += articles.size
    end
    assert_equal 60, article_count
  end

  test "v4 pdf allows a domestic customer without VAT number on both sides of 150 euros HT" do
    amounts = [ 100, 16_000 ].map do |price|
      scenario = build_scenario(price:, gross: price, basis: "ht", two_notes: false)
      invoice = issue(scenario)
      assert_nil invoice.legal_snapshot.dig("declarations", "customer_vat_number")
      assert_includes pdf_text(scenario, invoice), "Synthetic customer"
      invoice.fiscal_snapshot.fetch("totals").fetch("base_cents")
    end
    assert_operator amounts.first, :<, 15_000
    assert_operator amounts.last, :>, 15_000
  end

  test "v4 pdf displays declared customer VAT and GAEC capital nature without inventing them" do
    scenario = build_scenario(price: 100, gross: 100, basis: "ht", two_notes: false)
    invoice = issue(scenario)
    synthetic = invoice.dup
    synthetic.legal_snapshot = invoice.legal_snapshot.deep_dup
    legal = synthetic.legal_snapshot
    legal.fetch("issuer")["legal_form"] = "GAEC"
    legal.fetch("issuer")["capital"] = "1 000,00 €"
    legal.fetch("declarations")["customer_vat_number"] = "FR12345678901"
    legal.fetch("declarations")["gaec"] = { "status" => "approved", "confirmed" => true, "capital_nature" => "variable" }
    renderer = BillingDocumentPdf.send(:new, document: synthetic, invoice: synthetic)
    text = PDF::Reader.new(StringIO.new(renderer.render.pdf)).pages.map(&:text).join("\n")
    assert_includes text, "FR12345678901"
    assert_includes text, "Synthetic issuer — GAEC"
    assert_includes text, "1 000,00 € (capital variable)"

    legal.fetch("declarations")["customer_vat_number"] = nil
    legal.fetch("declarations")["gaec"] = { "status" => "not_gaec" }
    text = PDF::Reader.new(StringIO.new(renderer.render.pdf)).pages.map(&:text).join("\n")
    assert_not_includes text, "FR12345678901"
    assert_not_includes text, "capital variable"

    legal.fetch("declarations")["gaec"] = nil
    error = assert_raises(BillingDocumentPdf::MissingData) { renderer.render }
    assert_includes error.fields, :legal_declarations
  end

  private
    def pdf_text(scenario, document)
      context(scenario) do
        PDF::Reader.new(StringIO.new(BillingDocumentPdf.render(document:).pdf)).pages.map(&:text).join("\n")
      end
    end
end
