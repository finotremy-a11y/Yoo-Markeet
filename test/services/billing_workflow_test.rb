require "test_helper"
require "test_helpers/professional_scenario_helper"
require "test_helpers/billing_legal_test_helper"
require_relative "../support/billing_issuer_assignment_stub"
require "pdf/reader"
require "timeout"

class BillingWorkflowFixtures < ActiveSupport::TestCase
  @billing_fixture_class = true

  def self.runnable_methods
    return [] if instance_variable_defined?(:@billing_fixture_class)

    super
  end

  include ProfessionalScenarioHelper
  include BillingLegalTestHelper
  include BillingIssuerAssignmentStub
  self.fixture_table_names = []
  self.use_transactional_tests = false

  def users(name)
    { one: @seed_seller, two: @seed_buyer }.fetch(name)
  end

  def setup
    @previous_billing_enabled = Rails.configuration.x.billing_enabled
    skip "Requires a disposable isolated test database" unless ENV["BILLING_ISOLATED_TEST"] == "1"

    @scenario = build_scenario
    Rails.configuration.x.billing_enabled = true
  end

  def teardown
    Rails.configuration.x.billing_enabled = @previous_billing_enabled
    Current.reset
  end

  def build_scenario(price: 120, gross: 100, rate: "20", fee: 0, qualified: true, first_quantity: 2,
      basis: "ttc", two_notes: true, second_rate: nil, treatment: "taxable", tax_reference: nil, extra_lines: 0,
      payment_terms: "Synthetic terms")
    @seed_seller = User.create!(email_address: "billing-seller-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current, seller: true)
    @seed_buyer = User.create!(email_address: "billing-buyer-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    @seller = @seed_seller
    @buyer = @seed_buyer
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Synthetic farm")
    @seller_session = @seller.sessions.create!
    @buyer_session = @buyer.sessions.create!
    Current.session = @seller_session
    notes = ActsAsTenant.with_tenant(@shop) do
      @customer = ProfessionalCustomer.create!(name: "Synthetic customer", payment_terms:)
      @contact = @customer.professional_contacts.create!(shop: @shop, name: "Synthetic contact",
        email_address: @buyer.email_address, functions: %w[ordering delivery billing])
      @customer.professional_customer_accesses.create!(shop: @shop, user: @buyer, can_order: true)
      @product = Product.create!(name: "Synthetic apples", published: true, unit_code: "kg",
        minimum_quantity: "0.001", quantity_step: "0.001", tax_rate_percent: qualified ? rate : nil,
        tax_treatment: qualified ? treatment : nil, tax_legal_reference: tax_reference)
      @product.price_rules.create!(shop: @shop, created_by: @seller, customer_type: "professional", price_cents: price,
        price_basis: qualified ? basis : nil, gross_unit_ht_cents: qualified ? gross : nil)
      @product.price_rules.create!(shop: @shop, created_by: @seller, price_cents: price)
      ProductInventory.adjust!(product: @product, quantity: 20, movement_type: "receipt", reason: "Synthetic", actor: @seller)
      point = FulfillmentPoint.create!(name: "Synthetic pickup", mode: "pickup", location: "Synthetic yard", fee_cents: fee,
        fee_price_basis: fee.positive? && qualified ? basis : nil)
      @slot = point.fulfillment_slots.create!(shop: @shop, starts_at: 2.days.from_now,
        ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 10)
      @cart = Cart.create!(user: @buyer)
      @cart.cart_items.create!(product: @product, quantity: first_quantity)
      extra_lines.times do |index|
        product = Product.create!(name: "Article synthétique #{index + 1}", published: true, unit_code: "kg",
          minimum_quantity: "0.001", quantity_step: "0.001", tax_rate_percent: rate, tax_treatment: treatment,
          tax_legal_reference: tax_reference)
        product.price_rules.create!(shop: @shop, created_by: @seller, customer_type: "professional", price_cents: price,
          price_basis: basis, gross_unit_ht_cents: gross)
        product.price_rules.create!(shop: @shop, created_by: @seller, price_cents: price)
        ProductInventory.adjust!(product:, quantity: 1, movement_type: "receipt", reason: "Synthetic", actor: @seller)
        @cart.cart_items.create!(product:, quantity: 1)
      end
      first = submit_professional_order
      deliver_professional_order(first)
      result = [ first.reload.delivery_note ]
      if two_notes
        @product.update!(tax_rate_percent: second_rate) if second_rate
        @cart.cart_items.create!(product: @product, quantity: 1)
        second = submit_professional_order
        deliver_professional_order(second)
        result << second.reload.delivery_note
      end
      result
    end
    @seller_session.update!(selected_shop_id: @shop.id, shop_context_version: 1)
    Current.session = @seller_session
    draft, version, issuer = ActsAsTenant.with_tenant(@shop) do
      issuer = BillingIssuer.create!(shop: @shop, legal_reference: SecureRandom.uuid,
        legal_identity: { "name" => "Synthetic issuer" })
      BillingIssuerShop.create!(shop: @shop, billing_issuer_id: issuer.id)
      draft = InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id,
        month: notes.first.delivered_at.in_time_zone("Paris").strftime("%Y-%m"), note_ids: notes.map(&:id), key: SecureRandom.uuid)
      [ draft, InvoiceDraftWorkflow.generate!(actor: @seller, draft_id: draft.id, key: SecureRandom.uuid), issuer ]
    end
    @issuer ||= issuer
    legal_details = synthetic_billing_details(customer: @customer, notes:)
    { shop: @shop, seller: @seller, session: @seller_session, notes:, draft:, version:, issuer:, legal_details: }
  ensure
    Current.reset
  end

  def context(scenario = @scenario)
    Current.session = Session.find(scenario.fetch(:session).id)
    ActsAsTenant.with_tenant(scenario.fetch(:shop)) { yield }
  ensure
    Current.reset
  end

  def issuer_number(scenario = @scenario)
    ActsAsTenant.with_tenant(scenario.fetch(:shop)) { scenario.fetch(:issuer).reload.next_number }
  end

  def issue(scenario = @scenario, key: SecureRandom.uuid)
    context(scenario) do
      BillingWorkflow.issue!(actor: scenario.fetch(:seller), draft_id: scenario.fetch(:draft).id,
        version_id: scenario.fetch(:version).id, request_key: key, legal_details: scenario.fetch(:legal_details))
    end
  end

  def credit(invoice:, lines:, expected:, key: SecureRandom.uuid, scenario: @scenario, fees: [])
    context(scenario) do
      BillingWorkflow.credit!(actor: scenario.fetch(:seller), invoice_id: invoice.id, lines:, expected:, request_key: key, fees:,
        identity_confirmation: scenario.fetch(:legal_details).slice(:issuer, :customer), credit_intention: "original_invoice")
    end
  end
end

class BillingWorkflowTest < BillingWorkflowFixtures
  uses_transaction :test_simultaneous_credit_retries_consume_one_number,
    :test_each_shop_uses_its_own_issuer_and_sequence,
    :test_concurrent_distinct_credits_cannot_exceed_an_original_line,
    :test_concurrent_credits_freeze_successive_reduced_amounts,
    :test_concurrent_fee_credits_cannot_exceed_the_original_fee,
    :test_owner_sessions_revoked_while_invoice_and_credit_wait_are_denied

  test "pdf keeps multiple frozen rates and shows zero tax with two decimals" do
    scenario = build_scenario(price: 1, gross: 1, rate: "20", second_rate: "5.5", first_quantity: 1, basis: "ht")
    invoice = issue(scenario)
    result = context(scenario) { BillingDocumentPdf.render(document: invoice) }
    text = PDF::Reader.new(StringIO.new(result.pdf)).pages.map(&:text).join("\n")
    assert_includes text, "TVA 20,0 % : base 0,01 € · taxe 0,00 €"
    assert_includes text, "TVA 5,5 % : base 0,01 € · taxe 0,00 €"
    assert_includes text, "Total TTC : 0,02 €"
    scenario.fetch(:notes).each { |note| assert_includes text, "BL — identifiant #{note.id}" }
  end

  test "fee nature is required and rendered without changing the source" do
    scenario = build_scenario(price: 100, gross: 100, rate: "20", fee: 20, basis: "ht", two_notes: false)
    original = context(scenario) { scenario.fetch(:notes).first.reload.snapshot.deep_dup }
    details = scenario.fetch(:legal_details)
    fee = details[:operation][:deliveries].first.fetch(:fee)
    [ nil, { kind: "independent", description: "Synthetic service" }, { kind: "accessory", description: "" } ].each do |bad|
      details[:operation][:deliveries].first[:fee] = bad
      before = issuer_number(scenario)
      assert_raises(BillingWorkflow::Invalid) { issue(scenario) }
      assert_equal before, issuer_number(scenario)
    end
    details[:operation][:deliveries].first[:fee] = fee
    invoice = issue(scenario)
    text = context(scenario) { PDF::Reader.new(StringIO.new(BillingDocumentPdf.render(document: invoice).pdf)).pages.map(&:text).join("\n") }
    assert_includes text, "Synthétiques — frais accessoires"
    assert_equal original, context(scenario) { scenario.fetch(:notes).first.reload.snapshot }
  end

  test "pdf fee rows show each frozen allocated base once without inventing a delivery nature" do
    scenario = build_scenario(price: 100, gross: 100, fee: 120, basis: "ht", two_notes: false)
    invoice = issue(scenario)
    synthetic = invoice.dup
    synthetic.fiscal_snapshot = invoice.fiscal_snapshot.deep_dup
    fee = synthetic.fiscal_snapshot.fetch("fees").sole
    synthetic.fiscal_snapshot["fees"] = [ fee.merge("base_cents" => 40, "commercial_cents" => 40),
      fee.merge("base_cents" => 80, "commercial_cents" => 80, "tax_rate_percent" => "5.5") ]
    renderer = BillingDocumentPdf.send(:new, document: synthetic, invoice: synthetic)
    rows = renderer.send(:rows_by_note).values.flatten(1).select { |row| row.first.end_with?(" — frais accessoires") }
    assert_equal 2, rows.size
    assert_equal [ [ "0,40 €", "1", "0,40 €" ], [ "0,80 €", "1", "0,80 €" ] ],
      rows.map { |row| row.values_at(1, 2, 4) }
    assert rows.none? { |row| row.first.downcase.include?("livraison") }

    synthetic.legal_snapshot = invoice.legal_snapshot.deep_dup
    synthetic.legal_snapshot.fetch("operation").fetch("deliveries").first.fetch("fee")["kind"] = "unknown"
    error = assert_raises(BillingDocumentPdf::MissingData) { renderer.send(:rows_by_note) }
    assert_includes error.fields, :fee_kind
  end

  test "multiple delivery deadlines must be complete distinct and cover the invoice date" do
    scenario = build_scenario(price: 100, gross: 100, rate: "20", basis: "ht", two_notes: true)
    payment = scenario.fetch(:legal_details).fetch(:payment)
    deadlines = payment.fetch(:deadlines).deep_dup
    invalid_sets = [
      deadlines.take(1),
      [ deadlines.first, deadlines.first.deep_dup ],
      [ deadlines.first, deadlines.last.merge(latest_due_on: "2098-12-31") ]
    ]
    invalid_sets.each do |invalid|
      payment[:deadlines] = invalid
      before = issuer_number(scenario)
      assert_raises(BillingWorkflow::Invalid) { issue(scenario) }
      assert_equal before, issuer_number(scenario)
    end
    payment[:deadlines] = deadlines
    invoice = issue(scenario)
    assert_equal deadlines.map { |entry| entry[:note_id] }.sort,
      invoice.legal_snapshot.dig("payment", "deadlines").map { |entry| entry.fetch("note_id") }.sort
  end

  test "exemptions require matching confirmed legal mentions and are shown on the specimen" do
    scenario = build_scenario(price: 100, gross: 100, rate: "0", basis: "ht", two_notes: false,
      treatment: "exempt", tax_reference: "SYNTHETIC-EXEMPT")
    details = scenario.fetch(:legal_details)
    confirmation = details.fetch(:exemption_confirmations).first.deep_dup
    [ [], [ confirmation.merge(confirmed: false) ], [ confirmation.merge(tax_legal_reference: "OTHER") ],
      [ confirmation, confirmation ] ].each do |invalid|
      details[:exemption_confirmations] = invalid
      before = issuer_number(scenario)
      assert_raises(BillingWorkflow::Invalid) { issue(scenario) }
      assert_equal before, issuer_number(scenario)
    end
    details[:exemption_confirmations] = [ confirmation ]
    invoice = issue(scenario)
    text = context(scenario) { PDF::Reader.new(StringIO.new(BillingDocumentPdf.render(document: invoice).pdf)).pages.map(&:text).join("\n") }
    assert_includes text, "Synthetic exemption"
    assert_includes text, "SYNTHETIC-EXEMPT"
  end

  test "pdf renders frozen invoice and partial credit including fees without changing snapshots" do
    scenario = build_scenario(price: 1255, gross: 1255, rate: "20", fee: 120, basis: "ht")
    invoice = issue(scenario)
    line, fee = context(scenario) { [ invoice.billing_invoice_lines.order(:id).first, invoice.billing_invoice_fees.order(:id).first ] }
    credit_document = credit(invoice:, scenario:, lines: [ { original_line_id: line.id, quantity: "1" } ],
      fees: [ { original_fee_id: fee.id, commercial_cents: 60 } ],
      expected: { base_cents: 1315, tax_cents: 263, total_cents: 1578 })

    [ invoice, credit_document ].each do |document|
      before = [ document.snapshot.deep_dup, document.fiscal_snapshot.deep_dup, document.issuer_snapshot.deep_dup ]
      result = context(scenario) { BillingDocumentPdf.render(document:) }
      assert_equal BillingDocumentPdf::WARNINGS, result.warnings
      reader = PDF::Reader.new(StringIO.new(result.pdf))
      reader.pages.each do |page|
        assert_includes page.text, "SPÉCIMEN — TEST — NON VALABLE"
        assert_includes page.text, "adresse de facturation"
      end
      text = reader.pages.map(&:text).join("\n")
      assert_includes text, "Synthetic issuer"
      assert_includes text, "Synthetic customer"
      assert_includes text, "Synthetic apples"
      assert_includes text, "12,55 €"
      assert_includes text, "Synthétiques — frais accessoires"
      assert_includes text, "TVA 20,0 %"
      assert_includes text, "BL — identifiant #{scenario.fetch(:notes).first.id}"
      assert_equal before, context(scenario) { document.reload; [ document.snapshot, document.fiscal_snapshot, document.issuer_snapshot ] }
      if document.kind == "invoice"
        assert_includes text, "BL — identifiant #{scenario.fetch(:notes).last.id}"
        assert_includes text, "48,06 €"
      else
        assert_includes text, "Facture d’origine n° #{invoice.number}"
        assert_includes text, "0,60 €"
        assert_includes text, "15,78 €"
        assert_not_includes text, "BL — identifiant #{scenario.fetch(:notes).last.id}"
      end
    end
  end

  test "pdf obeys feature guard tenant and buyer permissions including revocation" do
    scenario = build_scenario(two_notes: false)
    invoice = issue(scenario)
    line = context(scenario) { invoice.billing_invoice_lines.first }
    credit_document = credit(invoice:, scenario:, lines: [ { original_line_id: line.id, quantity: "1" } ],
      expected: { base_cents: 100, tax_cents: 20, total_cents: 120 })
    buyer_session = @buyer_session
    buyer = @buyer
    customer = @customer
    Rails.configuration.x.billing_enabled = false
    assert_raises(BillingDocumentPdf::FeatureDisabled) { context(scenario) { BillingDocumentPdf.render(document: invoice) } }
    Rails.configuration.x.billing_enabled = true
    context(scenario) do
      customer.professional_customer_accesses.find_by!(user: buyer).update!(can_view_invoice_drafts: true, can_view_deliveries: true)
    end
    Current.session = buyer_session
    ActsAsTenant.with_tenant(scenario.fetch(:shop)) do
      [ invoice, credit_document ].each do |document|
        assert_includes PDF::Reader.new(StringIO.new(BillingDocumentPdf.render(document:).pdf)).pages.first.text, "Synthetic customer"
      end
      customer.professional_customer_accesses.find_by!(user: buyer).update!(can_view_invoice_drafts: false)
      [ invoice, credit_document ].each do |document|
        assert_raises(ActiveRecord::RecordNotFound) { BillingDocumentPdf.render(document:) }
      end
    end
    other = build_scenario(two_notes: false)
    [ invoice, credit_document ].each do |document|
      assert_raises(ActiveRecord::RecordNotFound) { context(other) { BillingDocumentPdf.render(document:) } }
    end
  ensure
    Current.reset
  end

  test "pdf rejects missing essential identity and unsupported characters rather than inventing or dropping them" do
    invoice = issue
    synthetic = invoice.dup
    synthetic.issuer_snapshot = invoice.issuer_snapshot.deep_dup
    synthetic.issuer_snapshot["legal_identity"].delete("name")
    error = assert_raises(BillingDocumentPdf::MissingData) do
      BillingDocumentPdf.send(:new, document: synthetic, invoice: synthetic).render
    end
    assert_includes error.fields, :issuer_name

    synthetic.issuer_snapshot = invoice.issuer_snapshot.deep_dup
    synthetic.issued_on = nil
    error = assert_raises(BillingDocumentPdf::MissingData) do
      BillingDocumentPdf.send(:new, document: synthetic, invoice: synthetic).render
    end
    assert_includes error.fields, :issue_date

    synthetic.issued_on = invoice.issued_on
    synthetic.fiscal_snapshot = invoice.fiscal_snapshot.deep_dup
    synthetic.fiscal_snapshot.fetch("lines").first.fetch("item")["product_name"] = "学校"
    assert_raises(BillingDocumentPdf::UnsupportedCharacter) do
      BillingDocumentPdf.send(:new, document: synthetic, invoice: synthetic).render
    end
  end

  test "pdf refuses incomplete or unsupported legal snapshots" do
    invoice = issue
    synthetic = invoice.dup
    [ nil, invoice.legal_snapshot.merge("version" => 2) ].each do |legal|
      synthetic.legal_snapshot = legal
      error = assert_raises(BillingDocumentPdf::MissingData) do
        BillingDocumentPdf.send(:new, document: synthetic, invoice: synthetic).render
      end
      assert_includes error.fields, :legal_snapshot
    end
    synthetic.legal_snapshot = invoice.legal_snapshot.deep_dup
    synthetic.legal_snapshot.fetch("customer")["billing_address"] = ""
    error = assert_raises(BillingDocumentPdf::MissingData) do
      BillingDocumentPdf.send(:new, document: synthetic, invoice: synthetic).render
    end
    assert_includes error.fields, :legal_customer

    synthetic.legal_snapshot = invoice.legal_snapshot.deep_dup
    synthetic.legal_snapshot.fetch("operation").fetch("deliveries").first.delete("purchase_order_references")
    error = assert_raises(BillingDocumentPdf::MissingData) do
      BillingDocumentPdf.send(:new, document: synthetic, invoice: synthetic).render
    end
    assert_includes error.fields, :legal_operation

    synthetic.legal_snapshot = invoice.legal_snapshot.deep_dup
    synthetic.legal_snapshot.fetch("payment").fetch("late_penalty")["kind"] = "unknown"
    error = assert_raises(BillingDocumentPdf::MissingData) do
      BillingDocumentPdf.send(:new, document: synthetic, invoice: synthetic).render
    end
    assert_includes error.fields, :late_penalty
  end

  test "credit pdf refuses a missing original date or incomplete amounts after reduction" do
    invoice = issue
    line = context { invoice.billing_invoice_lines.first }
    credit_document = credit(invoice:, lines: [ { original_line_id: line.id, quantity: "1" } ],
      expected: { base_cents: 100, tax_cents: 20, total_cents: 120 })
    synthetic = credit_document.dup
    synthetic.fiscal_snapshot = credit_document.fiscal_snapshot.deep_dup
    synthetic.fiscal_snapshot.delete("after_reduction")
    error = assert_raises(BillingDocumentPdf::MissingData) do
      BillingDocumentPdf.send(:new, document: synthetic, invoice: invoice).render
    end
    assert_includes error.fields, :after_reduction

    synthetic.fiscal_snapshot = credit_document.fiscal_snapshot.deep_dup
    synthetic.fiscal_snapshot.fetch("after_reduction").fetch("rates").first.delete("tax_cents")
    original = invoice.dup
    original.issued_on = nil
    error = assert_raises(BillingDocumentPdf::MissingData) do
      BillingDocumentPdf.send(:new, document: synthetic, invoice: original).render
    end
    assert_includes error.fields, :original_issue_date
    assert_includes error.fields, :after_reduction
  end

  test "pdf refuses an incomplete frozen exemption mention" do
    scenario = build_scenario(price: 100, gross: 100, rate: "0", basis: "ht", two_notes: false,
      treatment: "exempt", tax_reference: "SYNTHETIC-EXEMPT")
    invoice = issue(scenario)
    synthetic = invoice.dup
    synthetic.fiscal_snapshot = invoice.fiscal_snapshot.deep_dup
    synthetic.fiscal_snapshot.fetch("totals").fetch("qualifications").first["tax_legal_reference"] = nil
    error = assert_raises(BillingDocumentPdf::MissingData) do
      BillingDocumentPdf.send(:new, document: synthetic, invoice: synthetic).render
    end
    assert_includes error.fields, :exemption_mention

    synthetic.fiscal_snapshot = invoice.fiscal_snapshot.deep_dup
    synthetic.legal_snapshot = invoice.legal_snapshot.deep_dup
    synthetic.legal_snapshot.fetch("exemption_confirmations").first["legal_mention"] = ""
    error = assert_raises(BillingDocumentPdf::MissingData) do
      BillingDocumentPdf.send(:new, document: synthetic, invoice: synthetic).render
    end
    assert_includes error.fields, :exemption_mention
  end

  test "pdf retains every line and the specimen warning across pages" do
    invoice = issue
    synthetic = invoice.dup
    synthetic.fiscal_snapshot = invoice.fiscal_snapshot.deep_dup
    line = synthetic.fiscal_snapshot.fetch("lines").first
    synthetic.fiscal_snapshot["lines"] = 85.times.map do |index|
      line.deep_dup.tap { |copy| copy.fetch("item")["product_name"] = "Article synthétique #{index + 1}" }
    end
    synthetic.fiscal_snapshot["fees"] = []
    reader = PDF::Reader.new(StringIO.new(BillingDocumentPdf.send(:new, document: synthetic, invoice: synthetic).render.pdf))
    assert_operator reader.page_count, :>, 1
    reader.pages.each_with_index do |page, index|
      assert_includes page.text, "SPÉCIMEN — TEST — NON VALABLE"
      assert_includes page.text, "BL — identifiant #{line.fetch('source_note_id')}"
      assert_includes page.text, "Désignation"
      next if index.zero?

      assert_includes page.text, "Facture n° #{invoice.number}"
      assert_includes page.text, "Émetteur : Synthetic issuer"
      assert_includes page.text, "Client : Synthetic customer"
    end
    content = reader.pages.map(&:text).join("\n")
    (1..85).each { |index| assert_match(/Article synthétique #{index}(?!\d)/, content) }
  end

  test "continuation headers preserve long frozen names without covering the table" do
    invoice = issue
    synthetic = invoice.dup
    issuer = "#{'Émetteur synthétique ' * 14}Fin émetteur"
    customer = "#{'Client synthétique ' * 14}Fin client"
    synthetic.issuer_snapshot = invoice.issuer_snapshot.deep_dup
    synthetic.issuer_snapshot.fetch("legal_identity")["name"] = issuer
    synthetic.legal_snapshot = invoice.legal_snapshot.deep_dup
    synthetic.legal_snapshot.fetch("issuer")["name"] = issuer
    synthetic.legal_snapshot.fetch("customer")["name"] = customer
    synthetic.snapshot = invoice.snapshot.deep_dup
    synthetic.snapshot.fetch("deliveries").each { |delivery| delivery.fetch("content").fetch("professional")["name"] = customer }
    synthetic.fiscal_snapshot = invoice.fiscal_snapshot.deep_dup
    line = synthetic.fiscal_snapshot.fetch("lines").first
    synthetic.fiscal_snapshot["lines"] = 85.times.map { line.deep_dup }
    reader = PDF::Reader.new(StringIO.new(BillingDocumentPdf.send(:new, document: synthetic, invoice: synthetic).render.pdf))
    assert_operator reader.page_count, :>, 1
    reader.pages.drop(1).each do |page|
      header = page.text.split("BL — identifiant", 2).first
      assert_includes header, "Fin émetteur"
      assert_includes header, "Fin client"
      assert_includes page.text, "Désignation"
      receiver = PDF::Reader::PageTextReceiver.new
      page.walk(receiver)
      last_header = receiver.runs.find { |run| run.text.include?("Fin client") }
      first_body = receiver.runs.find { |run| run.text.include?("BL — identifiant") }
      assert last_header && first_body
      assert_operator last_header.y, :>, first_body.endy
    end
  end

  test "pdf keeps the example invoice and its totals on one page" do
    scenario = build_scenario(price: 1255, gross: 1255, rate: "20", fee: 120, basis: "ht", extra_lines: 18)
    delivery = scenario.fetch(:legal_details).fetch(:operation).fetch(:deliveries).first
    delivery[:purchase_order_status] = "present"
    delivery[:purchase_order_references] = [ "COMMANDE-SYNTHETIQUE-001" ]
    invoice = issue(scenario)
    reader = context(scenario) { PDF::Reader.new(StringIO.new(BillingDocumentPdf.render(document: invoice).pdf)) }

    assert_equal 1, reader.page_count
    text = reader.pages.first.text
    assert_includes text, "Article synthétique 18"
    assert_includes text, "Total TTC : 319,14 €"
    assert_includes text, "Indemnité forfaitaire"
  end

  test "pdf keeps totals and payment terms together when they fit on a page" do
    scenario = build_scenario(price: 1255, gross: 1255, rate: "20", fee: 120, basis: "ht", extra_lines: 24)
    invoice = issue(scenario)
    reader = context(scenario) { PDF::Reader.new(StringIO.new(BillingDocumentPdf.render(document: invoice).pdf)) }

    assert_operator reader.page_count, :>, 1
    summary_page = reader.pages.find { |page| page.text.include?("Total TTC") }
    assert_includes summary_page.text, "TVA 20,0 %"
    assert_includes summary_page.text, "Indemnité forfaitaire"
  end

  test "invoice and credit dates use Paris and retries keep their original date" do
    key = SecureRandom.uuid
    invoice = nil
    travel_to(Time.utc(2026, 12, 11, 22, 59)) do
      invoice = issue(key:)
      assert_equal Date.new(2026, 12, 11), invoice.issued_on
    end
    travel_to(Time.utc(2026, 12, 11, 23, 1)) do
      assert_equal invoice.id, issue(key:).id
      assert_equal Date.new(2026, 12, 11), invoice.reload.issued_on
      line = context { invoice.billing_invoice_lines.order(:id).first }
      result = credit(invoice:, lines: [ { original_line_id: line.id, quantity: "0.5" } ],
        expected: { base_cents: 50, tax_cents: 10, total_cents: 60 })
      assert_equal Date.new(2026, 12, 12), result.issued_on
    end
    error = assert_raises(ActiveRecord::StatementInvalid) do
      BillingDocument.transaction(requires_new: true) do
        context do
          attributes = invoice.attributes.except("id", "issued_on", "created_at", "updated_at")
          BillingDocument.insert_all!([ attributes.merge("number" => 999, "request_key" => SecureRandom.uuid) ])
        end
      end
    end
    assert_equal "billing_document_issued_on", error.cause.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME)
  end

  test "accounting status reports unknown closure and protects period history" do
    invoice = nil
    travel_to(Time.utc(2026, 6, 1, 12)) { invoice = issue }
    status = context { BillingAccountingPeriodStatus.for_document(invoice) }
    assert_equal [ :missing_period, nil ], [ status.status, status.accounting_deadline ]
    context do
      period = BillingAccountingPeriod.create!(shop: @shop, billing_issuer: @issuer, starts_on: Date.new(2026, 1, 1))
      status = BillingAccountingPeriodStatus.for_document(invoice)
      assert_equal [ :unknown_closure, nil ], [ status.status, status.accounting_deadline ]
      assert_raises(ActiveRecord::StatementInvalid) do
        BillingAccountingPeriod.transaction(requires_new: true) { period.update!(starts_on: Date.new(2025, 1, 1)) }
      end
      period.reload
      period.update!(closed_on: Date.new(2026, 12, 31), confirmed_at: Time.utc(2027, 1, 2),
        confirmed_by_id: @seller.id, evidence_reference: "SYNTHETIC", change_reason: "Synthetic close")
      status = BillingAccountingPeriodStatus.for_document(invoice)
      assert_equal [ :known, Date.new(2036, 12, 31) ], [ status.status, status.accounting_deadline ]
      assert_equal 1, ActiveRecord::Base.connection.select_value(
        "SELECT count(*) FROM billing_accounting_period_events WHERE billing_accounting_period_id = #{Integer(period.id)}"
      ).to_i
      period.update!(closed_on: Date.new(2026, 12, 30), change_reason: "Synthetic correction")
      actions = ActiveRecord::Base.connection.select_values(
        "SELECT action FROM billing_accounting_period_events WHERE billing_accounting_period_id = #{Integer(period.id)} ORDER BY id"
      )
      assert_equal %w[close correct], actions
      if ENV["BILLING_ISOLATED_TEST"] == "1"
        assert_raises(ActiveRecord::StatementInvalid) do
          BillingAccountingPeriod.transaction(requires_new: true) do
            ActiveRecord::Base.connection.execute("UPDATE billing_accounting_period_events SET reason = 'forged'")
          end
        end
      end
      assert_raises(ActiveRecord::StatementInvalid) do
        BillingAccountingPeriod.transaction(requires_new: true) do
          BillingAccountingPeriod.create!(shop: @shop, billing_issuer: @issuer, starts_on: Date.new(2026, 6, 1),
            closed_on: Date.new(2027, 5, 31), confirmed_at: Time.utc(2027, 6, 1), confirmed_by_id: @seller.id,
            evidence_reference: "SYNTHETIC", change_reason: "Synthetic close")
        end
      end
    end
    other_owner = User.create!(email_address: "other-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: other_owner, status: "accepted")
    other_shop = Shop.create!(user: other_owner, seller_application: application, name: "Synthetic other")
    assert_raises(ActiveRecord::RecordNotFound) do
      ActsAsTenant.with_tenant(other_shop) { BillingAccountingPeriodStatus.for_document(invoice) }
    end
  end

  test "disabled feature is checked before work and again in the transaction" do
    Rails.configuration.x.billing_enabled = false
    assert_raises(BillingWorkflow::FeatureDisabled) { issue }
    calls = 0
    original = BillingFeature.method(:enabled?)
    BillingFeature.define_singleton_method(:enabled?) { calls += 1; calls == 1 }
    assert_raises(BillingWorkflow::FeatureDisabled) { issue }
    assert_equal 3, calls
    assert_equal 1, issuer_number
  ensure
    BillingFeature.define_singleton_method(:enabled?, original) if original
  end

  test "invoice and partial credit retain sources, idempotency and immutable snapshots" do
    key = SecureRandom.uuid
    invoice = issue(key:)
    assert_equal invoice.id, issue(key:).id
    assert_equal @scenario.fetch(:version).snapshot, invoice.snapshot
    assert_equal @scenario.fetch(:notes).map(&:id).sort, context { invoice.billing_document_deliveries.pluck(:delivery_note_id).sort }
    line = context { invoice.billing_invoice_lines.order(:id).first }
    request = SecureRandom.uuid
    fields = { base_cents: 50, tax_cents: 10, total_cents: 60 }
    selection = [ { original_line_id: line.id, quantity: "0.500" } ]
    result = credit(invoice:, lines: selection, expected: fields, key: request)
    assert_equal result.id, credit(invoice:, lines: [ { original_line_id: line.id, quantity: "0.5" } ], expected: fields, key: request).id
    assert_equal invoice.id, result.original_invoice_id
    assert_equal 3, issuer_number
    assert_raises(ActiveRecord::StatementInvalid) do
      BillingDocument.transaction(requires_new: true) do
        context { BillingDocument.where(id: invoice.id).update_all(amount_cents: 1) }
      end
    end
  end

  test "successive credits freeze invoice amounts after reduction by rate without implying payment" do
    scenario = build_scenario(price: 100, gross: 100, rate: "20", second_rate: "5.5", basis: "ht")
    invoice = issue(scenario)
    original = invoice.fiscal_snapshot.deep_dup
    lines = context(scenario) { invoice.billing_invoice_lines.order(:id).to_a }
    key = SecureRandom.uuid
    first_input = { invoice:, lines: [ { original_line_id: lines.first.id, quantity: "1" } ],
      expected: { base_cents: 100, tax_cents: 20, total_cents: 120 }, scenario:, key: }
    first = credit(**first_input)
    first_pdf = context(scenario) { BillingDocumentFile.find_by!(billing_document: first, kind: "synthetic_original_pdf").content }
    first_remaining = first.fiscal_snapshot.fetch("after_reduction").fetch("rates").index_by { |row| row.fetch("tax_rate_percent") }
    assert_equal [ 100, 20 ], first_remaining.fetch("20.0").values_at("base_cents", "tax_cents")
    assert_equal [ 100, 6 ], first_remaining.fetch("5.5").values_at("base_cents", "tax_cents")
    second = credit(invoice:, lines: [ { original_line_id: lines.last.id, quantity: "1" } ],
      expected: { base_cents: 100, tax_cents: 6, total_cents: 106 }, scenario:)
    second_remaining = second.fiscal_snapshot.fetch("after_reduction").fetch("rates").index_by { |row| row.fetch("tax_rate_percent") }
    assert_equal [ 100, 20 ], second_remaining.fetch("20.0").values_at("base_cents", "tax_cents")
    assert_equal [ 0, 0 ], second_remaining.fetch("5.5").values_at("base_cents", "tax_cents")
    assert_equal first.id, credit(**first_input).id
    assert_equal first_pdf, context(scenario) { BillingDocumentFile.find_by!(billing_document: first, kind: "synthetic_original_pdf").content }
    assert_equal first_remaining, context(scenario) {
      first.reload.fiscal_snapshot.fetch("after_reduction").fetch("rates").index_by { |row| row.fetch("tax_rate_percent") }
    }
    assert_equal original, context(scenario) { invoice.reload.fiscal_snapshot }
    text = context(scenario) { PDF::Reader.new(StringIO.new(BillingDocumentPdf.render(document: second).pdf)).pages.map(&:text).join("\n") }
    assert_includes text, "Montants de la facture après réductions cumulées"
    assert_includes text, "TVA 5,5 % : base 0,00 € · taxe 0,00 €"
    assert_includes text, "Ces montants ne constituent pas un solde de paiement."
    before, after = text.split("Montants de la facture après réductions cumulées", 2)
    assert_includes before, "Net à déduire TTC : 1,06 €"
    assert_includes after, "Total HT : 1,00 €"
    assert_includes after, "Total TVA : 0,20 €"
    assert_includes after, "Total TTC : 1,20 €"
  end

  test "concurrent credits freeze successive reduced amounts" do
    invoice = issue
    line = context { invoice.billing_invoice_lines.order(:id).first }
    ready = Queue.new
    start = Queue.new
    threads = 2.times.map do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          start.pop
          credit(invoice:, lines: [ { original_line_id: line.id, quantity: "1" } ],
            expected: { base_cents: 100, tax_cents: 20, total_cents: 120 })
        end
      end
    end
    2.times { Timeout.timeout(10) { ready.pop } }
    2.times { start << true }
    documents = threads.map { |thread| Timeout.timeout(20) { thread.value } }.sort_by(&:number)
    assert_equal [ [ 200, 40 ], [ 100, 20 ] ], documents.map { |document|
      document.fiscal_snapshot.fetch("after_reduction").fetch("rates").sole.values_at("base_cents", "tax_cents")
    }
  ensure
    threads&.each { |thread| thread.join(20) }
  end

  test "reduced amounts reject an unknown rate and an exceeded frozen tax budget" do
    invoice = Struct.new(:fiscal_snapshot).new(
      { "totals" => { "rates" => [ { "tax_rate_percent" => "20", "base_cents" => 100, "tax_cents" => 20 } ] } }
    )
    [ [ "5.5", 1 ], [ "20", 21 ] ].each do |rate, tax|
      fiscal = { "totals" => { "rates" => [ { "tax_rate_percent" => rate, "base_cents" => 1, "tax_cents" => tax } ] } }
      assert_raises(BillingWorkflow::Invalid) do
        BillingWorkflow.send(:after_reduction!, invoice:, credits: [], fiscal:)
      end
    end
  end

  test "over-credit and altered expectations roll back the number" do
    invoice = issue
    line = context { invoice.billing_invoice_lines.order(:id).first }
    assert_raises(BillingWorkflow::Invalid) do
      credit(invoice:, lines: [ { original_line_id: line.id, quantity: 0.5 } ],
        expected: { base_cents: 50, tax_cents: 10, total_cents: 60 })
    end
    assert_raises(BillingWorkflow::Invalid) do
      credit(invoice:, lines: [ { original_line_id: line.id, quantity: "3" } ],
        expected: { base_cents: 300, tax_cents: 60, total_cents: 360 })
    end
    assert_equal 2, issuer_number
  end

  test "missing fiscal metadata and unknown fee basis are rejected without numbering" do
    missing = build_scenario(qualified: false)
    assert_raises(BillingWorkflow::Invalid) { issue(missing) }
    snapshot = @scenario.fetch(:version).snapshot.deep_dup
    content = snapshot.fetch("deliveries").first.fetch("content")
    content["fee_cents"] = 100
    content["total_cents"] += 100
    assert_equal :missing_fee_basis, assert_raises(BillingFiscalCalculation::Invalid) {
      BillingFiscalCalculation.invoice!(snapshot)
    }.code
    assert_equal 1, issuer_number(missing)
  end

  test "fee credits are explicit cumulative immutable and preserve the original source" do
    scenario = build_scenario(fee: 120, two_notes: false)
    invoice = issue(scenario)
    original = scenario.fetch(:notes).first.snapshot.deep_dup
    fee = context(scenario) { invoice.billing_invoice_fees.sole }
    assert_equal [ 100, 120, scenario.fetch(:seller).id ], [ fee.base_cents, fee.commercial_cents, fee.actor_id ]
    assert_equal "net", fee.data.fetch("allocation_method")
    key = SecureRandom.uuid
    params = { invoice:, lines: [], fees: [ { original_fee_id: fee.id, commercial_cents: 60 } ],
      expected: { base_cents: 50, tax_cents: 10, total_cents: 60 }, scenario:, key: }
    first = credit(**params)
    assert_equal first.id, credit(**params).id
    assert_equal [ 250, 50 ], first.fiscal_snapshot.fetch("after_reduction").fetch("rates").sole.values_at("base_cents", "tax_cents")
    credit_fee = context(scenario) { first.billing_credit_fees.sole }
    assert_equal 60, credit_fee.commercial_cents
    assert_raises(ActiveRecord::RecordNotUnique) do
      BillingInvoiceFee.transaction(requires_new: true) do
        context(scenario) do
          BillingInvoiceFee.insert_all!([ fee.attributes.except("id", "created_at", "updated_at") ])
        end
      end
    end
    assert_raises(ActiveRecord::StatementInvalid) do
      BillingCreditFee.transaction(requires_new: true) do
        context(scenario) { BillingCreditFee.where(id: credit_fee.id).update_all(commercial_cents: 1) }
      end
    end
    error = assert_raises(BillingWorkflow::Invalid) do
      credit(**params.merge(key: SecureRandom.uuid, fees: [ { original_fee_id: fee.id, commercial_cents: 120 } ],
        expected: { base_cents: 100, tax_cents: 20, total_cents: 120 }))
    end

    assert_equal :fee_budget_exceeded, error.code
    credit(**params.merge(key: SecureRandom.uuid))
    assert_equal original, scenario.fetch(:notes).first.reload.snapshot
    assert_raises(ActiveRecord::StatementInvalid) do
      BillingInvoiceFee.transaction(requires_new: true) do
        context(scenario) { BillingInvoiceFee.where(id: fee.id).update_all(commercial_cents: 1) }
      end
    end
  end

  test "a previously accepted fiscal confirmation must match the delivered fee" do
    previous_flag = Rails.configuration.x.fiscal_confirmation_enabled
    Rails.configuration.x.fiscal_confirmation_enabled = true
    valid = build_scenario(fee: 120, two_notes: false)
    assert issue(valid)

    stale = build_scenario(fee: 120, two_notes: false)
    context(stale) do
      order = stale.fetch(:notes).first.order
      summary = order.summary.deep_dup
      summary.fetch("fiscal_confirmation").fetch("rates").first["fee_ht_cents"] += 1
      Order.where(id: order.id).update_all(summary:)
    end
    number = issuer_number(stale)
    error = assert_raises(BillingWorkflow::Invalid) { issue(stale) }
    assert_equal :confirmation_mismatch, error.code
    assert_equal number, issuer_number(stale)
    context(stale) do
      order = stale.fetch(:notes).first.order
      event = order.order_events.find_by!(action: "submit")
      OrderEvent.where(id: event.id).update_all(operation: event.operation.merge("fiscal_confirmation" => order.summary.fetch("fiscal_confirmation")))
    end
    error = assert_raises(BillingWorkflow::Invalid) { issue(stale) }
    assert_equal :confirmation_mismatch, error.code
    assert_equal number, issuer_number(stale)
  ensure
    Rails.configuration.x.fiscal_confirmation_enabled = previous_flag
  end

  test "a total credit explicitly includes both products and fees" do
    scenario = build_scenario(fee: 120, two_notes: false)
    invoice = issue(scenario)
    line = context(scenario) { invoice.billing_invoice_lines.sole }
    fee = context(scenario) { invoice.billing_invoice_fees.sole }
    document = credit(invoice:, lines: [ { original_line_id: line.id, quantity: "2" } ],
      fees: [ { original_fee_id: fee.id, commercial_cents: 120 } ],
      expected: { base_cents: 300, tax_cents: 60, total_cents: 360 }, scenario:)
    assert_equal 360, document.amount_cents
    assert_equal [ 1, 1 ], context(scenario) { [ document.billing_credit_lines.count, document.billing_credit_fees.count ] }
  end

  test "another shop cannot issue or credit the original" do
    invoice = issue
    other = build_scenario
    assert_raises(ActiveRecord::RecordNotFound) do
      context(other) do
        BillingWorkflow.credit!(actor: other.fetch(:seller), invoice_id: invoice.id, lines: [], expected: {}, request_key: SecureRandom.uuid)
      end
    end
    assert_equal 2, issuer_number
  end

  test "a fee from another shop cannot be credited or linked in SQL" do
    own = build_scenario(fee: 120, two_notes: false)
    other = build_scenario(fee: 120, two_notes: false)
    invoice = issue(own)
    foreign_invoice = issue(other)
    own_fee = context(own) { invoice.billing_invoice_fees.sole }
    foreign_fee = context(other) { foreign_invoice.billing_invoice_fees.sole }
    expected = { base_cents: 50, tax_cents: 10, total_cents: 60 }
    error = assert_raises(BillingWorkflow::Invalid) do
      credit(invoice:, lines: [], fees: [ { original_fee_id: foreign_fee.id, commercial_cents: 60 } ], expected:, scenario: own)
    end
    assert_equal :original_fee_unavailable, error.code
    document = credit(invoice:, lines: [], fees: [ { original_fee_id: own_fee.id, commercial_cents: 60 } ], expected:, scenario: own)
    assert_raises(ActiveRecord::InvalidForeignKey) do
      BillingCreditFee.transaction(requires_new: true) do
        context(own) do
          BillingCreditFee.insert_all!([ { shop_id: own.fetch(:shop).id, billing_document_id: document.id,
            original_invoice_id: invoice.id, billing_invoice_fee_id: foreign_fee.id, base_cents: 50,
            commercial_cents: 60, data: {} } ])
        end
      end
    end
  end

  test "a stale selected shop session cannot issue" do
    context do
      Session.where(id: Current.session.id).update_all(selected_shop_id: nil, shop_context_version: 2)
      assert_raises(Pundit::NotAuthorizedError) do
        BillingWorkflow.issue!(actor: @scenario.fetch(:seller), draft_id: @scenario.fetch(:draft).id,
          version_id: @scenario.fetch(:version).id, request_key: SecureRandom.uuid)
      end
    end
    assert_equal 1, issuer_number
  end

  test "missing database immutability trigger blocks issuance" do
    admin_url = ENV["BILLING_TEST_ADMIN_URL"]
    skip "Private test database administrator is unavailable" unless admin_url

    connection = PG.connect(admin_url)
    connection.exec("ALTER TABLE billing_documents DISABLE TRIGGER billing_documents_immutable")
    assert_raises(BillingWorkflow::SchemaUnavailable) { issue }
    assert_raises(RuntimeError) { ActiveRecord::SchemaDumper.dump(ActiveRecord::Base.connection_pool, StringIO.new) }
    connection.exec("DROP TRIGGER billing_documents_immutable ON billing_documents")
    connection.exec("CREATE TRIGGER billing_documents_immutable BEFORE UPDATE ON billing_documents " \
      "FOR EACH ROW EXECUTE FUNCTION prevent_billing_record_mutation()")
    assert_raises(BillingWorkflow::SchemaUnavailable) { issue }
    assert_raises(RuntimeError) { ActiveRecord::SchemaDumper.dump(ActiveRecord::Base.connection_pool, StringIO.new) }
    assert_equal 1, issuer_number
  ensure
    if connection
      connection.exec("DROP TRIGGER IF EXISTS billing_documents_immutable ON billing_documents")
      connection.exec("CREATE TRIGGER billing_documents_immutable BEFORE UPDATE OR DELETE ON billing_documents " \
        "FOR EACH ROW EXECUTE FUNCTION prevent_billing_record_mutation()")
    end
    connection&.close
  end

  test "composite foreign keys reject linking a document to another shop" do
    invoice = issue
    other = build_scenario
    assert_raises(ActiveRecord::InvalidForeignKey) do
      context(other) do
        BillingDocumentDelivery.transaction(requires_new: true) do
          BillingDocumentDelivery.insert_all!([ { shop_id: other.fetch(:shop).id, billing_document_id: invoice.id,
            delivery_note_id: other.fetch(:notes).first.id } ])
        end
      end
    end
  end

  test "a missing fee immutability trigger blocks issuance" do
    admin_url = ENV["BILLING_TEST_ADMIN_URL"]
    skip "Private test database administrator is unavailable" unless admin_url

    connection = PG.connect(admin_url)
    connection.exec("ALTER TABLE billing_invoice_fees DISABLE TRIGGER billing_invoice_fees_immutable")
    assert_raises(BillingWorkflow::SchemaUnavailable) { issue }
    assert_raises(RuntimeError) { ActiveRecord::SchemaDumper.dump(ActiveRecord::Base.connection_pool, StringIO.new) }
    assert_equal 1, issuer_number
  ensure
    connection&.exec("ALTER TABLE billing_invoice_fees ENABLE TRIGGER billing_invoice_fees_immutable")
    connection&.close
  end

  test "simultaneous credit retries consume one number" do
    invoice = issue
    line = context { invoice.billing_invoice_lines.order(:id).first }
    key = SecureRandom.uuid
    ready = Queue.new
    start = Queue.new
    threads = 2.times.map do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          start.pop
          credit(invoice:, lines: [ { original_line_id: line.id, quantity: "0.5" } ],
            expected: { base_cents: 50, tax_cents: 10, total_cents: 60 }, key:).id
        end
      end
    end
    2.times { Timeout.timeout(10) { ready.pop } }
    2.times { start << true }
    ids = threads.map { |thread| Timeout.timeout(20) { thread.value } }
    assert_equal 1, ids.uniq.size
    assert_equal 3, issuer_number
  ensure
    threads&.each { |thread| thread.join(20) }
  end

  test "unreconstructible fractional TTC becomes an explicit business refusal" do
    invoice = issue
    line = context { invoice.billing_invoice_lines.order(:id).first }
    error = assert_raises(BillingWorkflow::Invalid) do
      credit(invoice:, lines: [ { original_line_id: line.id, quantity: "0.125" } ],
        expected: { base_cents: 13, tax_cents: 3, total_cents: 16 })
    end
    assert_equal :unreconstructible_ttc, error.code
    assert_equal 2, issuer_number
  end

  test "collaborators can read but cannot issue or retry credits even with all source permissions" do
    staff = User.create!(email_address: "billing-staff-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    session = staff.sessions.create!(selected_shop_id: @scenario.fetch(:shop).id, shop_context_version: 1)
    context do
      membership = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      %w[professional_customers invoice_drafts deliveries].each do |permission|
        membership.permissions.create!(shop: @scenario.fetch(:shop), permission:, granted_by: @scenario.fetch(:seller),
          granted_at: Time.current)
      end
    end
    staff_scenario = @scenario.merge(seller: staff, session:)
    invoice_key = SecureRandom.uuid
    assert_raises(Pundit::NotAuthorizedError) { issue(staff_scenario, key: invoice_key) }
    assert_equal 1, issuer_number
    invoice = issue(key: invoice_key)
    line = context { invoice.billing_invoice_lines.order(:id).first }
    selection = [ { original_line_id: line.id, quantity: "0.5" } ]
    expected = { base_cents: 50, tax_cents: 10, total_cents: 60 }
    key = SecureRandom.uuid
    owner_credit = credit(invoice:, lines: selection, expected:, key:)
    context(staff_scenario) do
      assert InvoiceDraftPolicy.new(staff, @scenario.fetch(:draft)).show?
      assert BillingDocumentPolicy::Scope.new(staff, BillingDocument).resolve.exists?(id: invoice.id)
    end
    assert_raises(Pundit::NotAuthorizedError) { issue(staff_scenario, key: invoice_key) }
    assert_raises(Pundit::NotAuthorizedError) { credit(invoice:, lines: selection, expected:, key:, scenario: staff_scenario) }
    assert_raises(Pundit::NotAuthorizedError) { credit(invoice:, lines: selection, expected:, scenario: staff_scenario) }
    assert_equal owner_credit.id, credit(invoice:, lines: selection, expected:, key:).id
    assert_equal 3, issuer_number
  end

  test "owner sessions revoked while invoice and credit wait are denied" do
    key = SecureRandom.uuid
    invoice = issue(key:)
    line = context { invoice.billing_invoice_lines.order(:id).first }
    other_session = @scenario.fetch(:seller).sessions.create!(
      selected_shop_id: @scenario.fetch(:shop).id, shop_context_version: 1
    )
    actions = [
      [ @scenario.fetch(:session).id, lambda {
        BillingWorkflow.issue!(actor: @scenario.fetch(:seller), draft_id: @scenario.fetch(:draft).id,
          version_id: @scenario.fetch(:version).id, request_key: key)
      } ],
      [ other_session.id, lambda {
        BillingWorkflow.credit!(actor: @scenario.fetch(:seller), invoice_id: invoice.id,
          lines: [ { original_line_id: line.id, quantity: "0.5" } ],
          expected: { base_cents: 50, tax_cents: 10, total_cents: 60 }, request_key: SecureRandom.uuid)
      } ]
    ]
    started = Queue.new
    workers = []
    User.transaction do
      User.lock.find(@scenario.fetch(:seller).id)
      actions.each do |session_id, action|
        workers << Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do |connection|
            Current.session = Session.find(session_id)
            ActsAsTenant.with_tenant(@scenario.fetch(:shop)) do
              started << connection.select_value("SELECT pg_backend_pid()").to_i
              action.call
              :issued
            end
          rescue Pundit::NotAuthorizedError
            :denied
          ensure
            Current.reset
          end
        end
      end
      pids = 2.times.map { Timeout.timeout(10) { started.pop } }
      Timeout.timeout(10) do
        ActiveRecord::Base.uncached do
          loop do
            blocked = pids.all? do |pid|
              User.connection.select_value("SELECT wait_event_type = 'Lock' FROM pg_stat_activity WHERE pid = #{Integer(pid)}")
            end
            break if blocked
            raise "Emission finished before revocation" unless workers.all?(&:alive?)

            sleep 0.02
          end
        end
      end
      Session.where(id: actions.map(&:first)).destroy_all
    end
    assert_equal [ :denied, :denied ], workers.map { |worker| Timeout.timeout(10) { worker.value } }
    assert_equal 2, issuer_number
    assert_equal 1, ActsAsTenant.with_tenant(@scenario.fetch(:shop)) { BillingDocument.count }
  ensure
    workers&.each { |worker| worker.join(10) }
  end

  def await_issuer_workers(threads, start:, active_error:, timeout: 20, shutdown_timeout: 5)
    2.times { start << true } if start
    worker_errors = []
    timed_out = []
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    threads&.each_with_index do |thread, index|
      begin
        remaining = [ deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC), 0 ].max
        next if thread.join(remaining)

        worker_errors << Timeout::Error.new("Timed out waiting for issuer worker #{index + 1}; terminating it")
        timed_out << [ thread, index ]
        thread.kill
      rescue Exception => error # All workers must finish even when a test assertion fails in one.
        worker_errors << error
      end
    end
    shutdown_deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + shutdown_timeout
    timed_out.each do |thread, index|
      begin
        remaining = [ shutdown_deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC), 0 ].max
        next if thread.join(remaining)

        worker_errors << Timeout::Error.new("Issuer worker #{index + 1} did not terminate after being killed")
      rescue Exception => error
        worker_errors << error
      end
    end
    (active_error ? worker_errors : worker_errors.drop(1)).each { |error| warn error.full_message }
    raise worker_errors.first if active_error.nil? && worker_errors.any?
  end

  test "each shop uses its own issuer and sequence" do
    other = build_scenario
    assert_not_equal @scenario.fetch(:issuer).id, other.fetch(:issuer).id
    assert_raises(ActiveRecord::StatementInvalid) do
      context { BillingIssuer.where(id: @issuer.id).update_all(shop_id: other.fetch(:shop).id) }
    end
    ActsAsTenant.with_tenant(other.fetch(:shop)) do
      assert_nil BillingIssuer.find_by(id: @issuer.id)
      assert_not BillingIssuerShop.exists?(billing_issuer_id: @issuer.id)
      assert BillingIssuerShop.exists?(billing_issuer_id: other.fetch(:issuer).id)
    end
    ready = Queue.new
    start = Queue.new
    threads = []
    [ @scenario, other ].each do |scenario|
      threads << Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          start.pop
          issue(scenario).number
        end
      end
    end
    2.times { Timeout.timeout(10) { ready.pop } }
    2.times { start << true }
    assert_equal [ 1, 1 ], threads.map { |thread| Timeout.timeout(20) { thread.value } }.sort
    assert_equal 2, issuer_number
    assert_equal 2, issuer_number(other)
  ensure
    await_issuer_workers(threads, start:, active_error: $!)
  end

  test "an unassigned shop cannot use a different shop issuer" do
    other = build_scenario
    context(other) do
      BillingIssuerShop.where(billing_issuer_id: other.fetch(:issuer).id).delete_all
      document = BillingDocument.new(shop: other.fetch(:shop), billing_issuer_id: @issuer.id, kind: "invoice")
      assert_not document.valid?
      assert_includes document.errors.attribute_names, :billing_issuer_id
    end
    assert_raises(ActiveRecord::RecordNotFound) { issue(other) }
    assert_equal 1, issuer_number
    assert_equal 1, issuer_number(other)
  end

  test "a cross shop issuer assignment cannot consume either sequence" do
    other = build_scenario
    before_documents = context { BillingDocument.count }
    with_issuer_assignment(shop: @scenario.fetch(:shop), issuer: other.fetch(:issuer)) do
      assert_raises(ActiveRecord::RecordNotFound) { issue(@scenario) }
    end
    assert_equal 1, issuer_number
    assert_equal 1, issuer_number(other)
    assert_equal before_documents, context { BillingDocument.count }
  end

  test "final tax rounding residual is rejected without consuming a number" do
    scenario = build_scenario(price: 1, gross: 1, basis: "ht", rate: "20", first_quantity: 3, two_notes: false)
    invoice = issue(scenario)
    line = context(scenario) { invoice.billing_invoice_lines.first }
    [ 2, 1 ].each do |remaining_base|
      document = credit(invoice:, lines: [ { original_line_id: line.id, quantity: "1" } ],
        expected: { base_cents: 1, tax_cents: 0, total_cents: 1 }, scenario:)
      assert_equal [ remaining_base, 1 ],
        document.fiscal_snapshot.fetch("after_reduction").fetch("rates").sole.values_at("base_cents", "tax_cents")
    end
    error = assert_raises(BillingWorkflow::Invalid) do
      credit(invoice:, lines: [ { original_line_id: line.id, quantity: "1" } ],
        expected: { base_cents: 1, tax_cents: 0, total_cents: 1 }, scenario:)
    end
    assert_equal :final_rate_rounding_mismatch, error.code
    assert_equal 4, issuer_number(scenario)
  end

  test "concurrent distinct credits cannot exceed an original line" do
    invoice = issue
    line = context { invoice.billing_invoice_lines.order(:id).last }
    ready = Queue.new
    start = Queue.new
    threads = 2.times.map do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          start.pop
          begin
            credit(invoice:, lines: [ { original_line_id: line.id, quantity: "1" } ],
              expected: { base_cents: 100, tax_cents: 20, total_cents: 120 }).id
          rescue BillingWorkflow::Invalid => error
            error.code
          end
        end
      end
    end
    2.times { Timeout.timeout(10) { ready.pop } }
    2.times { start << true }
    results = threads.map { |thread| Timeout.timeout(20) { thread.value } }
    assert_equal 1, results.count { |result| result.is_a?(Integer) }
    assert_equal 1, results.count(:line_budget_exceeded)
    assert_equal 3, issuer_number
  ensure
    threads&.each { |thread| thread.join(20) }
  end

  test "concurrent fee credits cannot exceed the original fee" do
    scenario = build_scenario(fee: 120, two_notes: false)
    invoice = issue(scenario)
    fee = context(scenario) { invoice.billing_invoice_fees.sole }
    ready = Queue.new
    start = Queue.new
    threads = 2.times.map do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          start.pop
          begin
            credit(invoice:, lines: [], fees: [ { original_fee_id: fee.id, commercial_cents: 120 } ],
              expected: { base_cents: 100, tax_cents: 20, total_cents: 120 }, scenario:).id
          rescue BillingWorkflow::Invalid => error
            error.code
          end
        end
      end
    end
    2.times { Timeout.timeout(10) { ready.pop } }
    2.times { start << true }
    results = threads.map { |thread| Timeout.timeout(20) { thread.value } }
    assert_equal 1, results.count { |result| result.is_a?(Integer) }
    assert_equal 1, results.count(:fee_budget_exceeded)
  ensure
    threads&.each { |thread| thread.join(20) }
  end
end
