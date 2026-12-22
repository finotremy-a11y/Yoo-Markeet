require "test_helper"
require "test_helpers/professional_scenario_helper"
require "test_helpers/billing_legal_test_helper"
require "pdf/reader"
require "timeout"

class BillingLegalSnapshotTest < ActiveSupport::TestCase
  include ProfessionalScenarioHelper
  include BillingLegalTestHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false
  uses_transaction :test_concurrent_address_archive_commits_before_issuance

  def users(name)
    { one: @seller, two: @buyer }.fetch(name)
  end

  def setup
    @previous_billing_enabled = Rails.configuration.x.billing_enabled
    skip "Requires a disposable isolated test database" unless ENV["BILLING_ISOLATED_TEST"] == "1"

    Rails.configuration.x.billing_enabled = true
    @seller = User.create!(email_address: "legal-seller-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current, seller: true)
    @buyer = User.create!(email_address: "legal-buyer-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Synthetic farm")
    @seller_session = @seller.sessions.create!
    @buyer_session = @buyer.sessions.create!
    Current.session = @seller_session

    ActsAsTenant.with_tenant(@shop) do
      @customer = ProfessionalCustomer.create!(name: "Synthetic customer", payment_terms: "Synthetic terms")
      @address = @customer.professional_addresses.create!(shop: @shop, purpose: "billing",
        address: "1 Synthetic street, 00000 Example")
      @contact = @customer.professional_contacts.create!(shop: @shop, name: "Synthetic contact",
        email_address: @buyer.email_address, functions: %w[ordering delivery billing])
      @customer.professional_customer_accesses.create!(shop: @shop, user: @buyer, can_order: true)
      @product = Product.create!(name: "Synthetic apples", published: true, unit_code: "kg",
        minimum_quantity: "0.001", quantity_step: "0.001", tax_rate_percent: "20", tax_treatment: "taxable")
      @product.price_rules.create!(shop: @shop, created_by: @seller, customer_type: "professional", price_cents: 120,
        price_basis: "ttc", gross_unit_ht_cents: 100)
      @product.price_rules.create!(shop: @shop, created_by: @seller, price_cents: 120)
      ProductInventory.adjust!(product: @product, quantity: 20, movement_type: "receipt", reason: "Synthetic", actor: @seller)
      point = FulfillmentPoint.create!(name: "Synthetic pickup", mode: "pickup", location: "Synthetic yard", fee_cents: 0)
      @slot = point.fulfillment_slots.create!(shop: @shop, starts_at: 2.days.from_now,
        ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 10)
      @cart = Cart.create!(user: @buyer)
      @cart.cart_items.create!(product: @product, quantity: 2)
      order = submit_professional_order
      deliver_professional_order(order)
      @note = order.reload.delivery_note
    end
    @seller_session.update!(selected_shop_id: @shop.id, shop_context_version: 1)
    Current.session = @seller_session
    ActsAsTenant.with_tenant(@shop) do
      @issuer = BillingIssuer.create!(shop: @shop, legal_reference: SecureRandom.uuid,
        legal_identity: { "name" => "Synthetic issuer" })
      BillingIssuerShop.create!(shop: @shop, billing_issuer_id: @issuer.id)
      @draft = InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id,
        month: @note.delivered_at.in_time_zone("Paris").strftime("%Y-%m"), note_ids: [ @note.id ], key: SecureRandom.uuid)
      @version = InvoiceDraftWorkflow.generate!(actor: @seller, draft_id: @draft.id, key: SecureRandom.uuid)
    end
    @details = synthetic_billing_details(customer: @customer, notes: [ @note ])
    @details[:issuer][:address] = "2 Synthetic street, 00000 Example"
    @details[:issuer][:billing_address] = "4 Synthetic street, 00000 Example"
    @details[:customer][:address] = @address.address
    @details[:operation][:deliveries].first[:address] = "3 Synthetic street, 00000 Example"
  ensure
    Current.reset
  end

  def teardown
    Rails.configuration.x.billing_enabled = @previous_billing_enabled
    Current.reset
  end

  def context
    Current.session = Session.find(@seller_session.id)
    ActsAsTenant.with_tenant(@shop) { yield }
  ensure
    Current.reset
  end

  def issue(details: @details, key: SecureRandom.uuid)
    context do
      BillingWorkflow.issue!(actor: @seller, draft_id: @draft.id, version_id: @version.id,
        request_key: key, legal_details: details)
    end
  end

  def credit(invoice:, confirmation: @details.slice(:issuer, :customer), key: SecureRandom.uuid,
      intention: "original_invoice", declarations: nil)
    context do
      line = invoice.billing_invoice_lines.order(:id).first
      BillingWorkflow.credit!(actor: @seller, invoice_id: invoice.id,
        lines: [ { original_line_id: line.id, quantity: "0.5" } ],
        expected: { base_cents: 50, tax_cents: 10, total_cents: 60 },
        request_key: key, identity_confirmation: confirmation, credit_intention: intention, declarations:)
    end
  end

  def with_historical_renderer(version)
    return yield if version >= 3

    original = BillingDocumentPdf.method(:render_synthetic_original)
    BillingDocumentPdf.define_singleton_method(:render_synthetic_original) do |**|
      pdf = Prawn::Document.new
      pdf.text("SYNTHETIC HISTORICAL ORIGINAL - TEST ONLY")
      BillingDocumentPdf::Result.new(pdf: pdf.render, warnings: [])
    end
    yield
  ensure
    BillingDocumentPdf.define_singleton_method(:render_synthetic_original, original) if original
  end

  def without_regeneration
    original = BillingDocumentPdf.method(:render_synthetic_original)
    BillingDocumentPdf.define_singleton_method(:render_synthetic_original) { |**| raise "historical original regenerated" }
    yield
  ensure
    BillingDocumentPdf.define_singleton_method(:render_synthetic_original, original)
  end

  test "v4 requires qualified goods and an explicit consistent GAEC status" do
    invalid = []
    details = @details.deep_dup
    details.delete(:declarations)
    invalid << details
    details = @details.deep_dup
    details[:declarations][:transaction] = "unknown"
    invalid << details
    details = @details.deep_dup
    details[:operation][:category] = "services"
    invalid << details
    details = @details.deep_dup
    details[:operation][:vat_on_debits] = true
    invalid << details
    details = @details.deep_dup
    details[:declarations][:gaec] = nil
    invalid << details
    details = @details.deep_dup
    details[:declarations][:gaec] = { status: "approved", confirmed: true, capital_nature: "fixed" }
    invalid << details
    details = @details.deep_dup
    details[:declarations][:gaec] = { status: "unknown" }
    invalid << details
    details = @details.deep_dup
    details[:issuer][:name] = "GAEC Synthetic issuer"
    invalid << details
    details = @details.deep_dup
    details[:issuer][:legal_form] = "GAEC"
    invalid << details
    invalid.each do |value|
      assert_raises(BillingWorkflow::Invalid) { issue(details: value) }
      assert_equal 1, next_number
    end
    invoice = issue
    assert_equal 4, invoice.legal_snapshot.fetch("version")
    assert_equal @details.fetch(:declarations).deep_stringify_keys, invoice.legal_snapshot.fetch("declarations")
  end

  test "v4 checks GAEC confirmation capital nature and optional declared customer VAT" do
    details = @details.deep_dup
    details[:issuer][:legal_form] = "GAEC"
    details[:declarations][:gaec] = { status: "approved", confirmed: true, capital_nature: "variable" }
    details[:declarations][:customer_vat_number] = "FR123"
    deliveries = @version.snapshot.fetch("deliveries").deep_dup
    build = lambda do |value|
      context do
        BillingLegalSnapshot.invoice!(details: value, issuer: { "legal_identity" => @issuer.legal_identity },
          customer: @customer, deliveries:, actor: @seller, fiscal: { "lines" => [], "fees" => [] })
      end
    end
    snapshot = build.call(details)
    assert_equal "FR123", snapshot.dig("declarations", "customer_vat_number")
    assert_equal "variable", snapshot.dig("declarations", "gaec", "capital_nature")
    assert_equal details[:issuer][:capital], snapshot.dig("issuer", "capital")
    [ nil, { status: "not_gaec" }, { status: "approved", confirmed: false, capital_nature: "variable" },
      { status: "approved", confirmed: true, capital_nature: "unknown" },
      { status: "approved", confirmed: true, capital_nature: "fixed", capital_amount_cents: 100_000 } ].each do |gaec|
      invalid = details.deep_dup
      invalid[:declarations][:gaec] = gaec
      assert_raises(BillingWorkflow::Invalid) { build.call(invalid) }
    end
    inconsistent = details.deep_dup
    inconsistent[:issuer][:capital] = "Capital fixe : 1000 EUR"
    assert_raises(BillingWorkflow::Invalid) { build.call(inconsistent) }
    inconsistent[:issuer][:capital] = "inconnu"
    assert_raises(BillingWorkflow::Invalid) { build.call(inconsistent) }
    deliveries.first.fetch("content").fetch("professional")["vat_number"] = "FR456"
    assert_raises(BillingWorkflow::Invalid) { build.call(details) }
    details[:declarations][:customer_vat_number] = nil
    assert_nil build.call(details).dig("declarations", "customer_vat_number")
    assert_equal "FR456", deliveries.first.dig("content", "professional", "vat_number")
    details[:declarations][:customer_vat_number] = "FR456"
    assert_equal "FR456", build.call(details).dig("declarations", "customer_vat_number")
  end

  test "credit intention is explicit frozen and included in idempotency" do
    invoice = issue
    assert_raises(BillingWorkflow::Invalid) { credit(invoice:, intention: nil) }
    assert_raises(BillingWorkflow::Invalid) { credit(invoice:, intention: "other") }
    assert_equal 2, next_number
    key = SecureRandom.uuid
    document = credit(invoice:, key:, intention: "refund")
    assert_equal "refund", document.legal_snapshot.fetch("credit_intention")
    bytes = context { BillingDocumentFile.find_by!(billing_document: document, kind: "synthetic_original_pdf").verified_bytes! }
    assert_equal document.id, without_regeneration { credit(invoice:, key:, intention: "refund") }.id
    assert_equal bytes, context { BillingDocumentFile.find_by!(billing_document: document, kind: "synthetic_original_pdf").verified_bytes! }
    assert_raises(BillingWorkflow::Invalid) { credit(invoice:, key:, intention: "next_invoice") }
    assert_equal 3, next_number
  end

  test "v3 invoice credit requires declarations and keeps original frozen sections" do
    details = @details.except(:declarations)
    original = BillingLegalSnapshot.method(:invoice!)
    invoice = begin
      BillingLegalSnapshot.define_singleton_method(:invoice!) { |**args| original.call(**args.merge(snapshot_version: 3)) }
      issue(details:)
    ensure
      BillingLegalSnapshot.define_singleton_method(:invoice!, original)
    end
    assert_raises(BillingWorkflow::Invalid) { credit(invoice:) }
    declarations = @details[:declarations].merge(customer_vat_number: "FR123")
    key = SecureRandom.uuid
    document = credit(invoice:, key:, intention: "next_invoice", declarations:)
    assert_equal 4, document.legal_snapshot.fetch("version")
    %w[issuer customer operation payment exemption_confirmations].each do |section|
      assert_equal invoice.legal_snapshot.fetch(section), document.legal_snapshot.fetch(section)
    end
    assert_equal "next_invoice", document.legal_snapshot.fetch("credit_intention")
    assert_equal "FR123", document.legal_snapshot.dig("declarations", "customer_vat_number")
    assert_equal invoice.legal_snapshot.dig("issuer", "capital"), document.legal_snapshot.dig("issuer", "capital")
    assert_equal document.id, credit(invoice:, key:, intention: "next_invoice", declarations:).id
    changed = declarations.merge(transaction: "other")
    assert_raises(BillingWorkflow::Invalid) { credit(invoice:, key:, intention: "next_invoice", declarations: changed) }
    incompatible_vat = invoice.dup
    incompatible_vat.snapshot = invoice.snapshot.deep_dup
    incompatible_vat.snapshot.fetch("deliveries").first.fetch("content").fetch("professional")["vat_number"] = "FR456"
    assert_raises(BillingWorkflow::Invalid) do
      context do
        BillingLegalSnapshot.credit!(confirmation: @details.slice(:issuer, :customer), invoice: incompatible_vat,
          issuer: invoice.issuer_snapshot, customer: @customer, actor: @seller,
          credit_intention: "refund", declarations:)
      end
    end
    incompatible = invoice.dup
    incompatible.legal_snapshot = invoice.legal_snapshot.deep_dup
    incompatible.legal_snapshot["operation"]["category"] = "services"
    assert_raises(BillingWorkflow::Invalid) do
      context do
        BillingLegalSnapshot.credit!(confirmation: @details.slice(:issuer, :customer), invoice: incompatible,
          issuer: invoice.issuer_snapshot, customer: @customer, actor: @seller,
          credit_intention: "refund", declarations: @details[:declarations])
      end
    end
  end

  test "a v3 GAEC credit keeps its original capital and requires approved status" do
    @details[:issuer][:legal_form] = "GAEC"
    @details[:issuer][:capital] = "Capital variable : 1000 EUR"
    original = BillingLegalSnapshot.method(:invoice!)
    invoice = begin
      BillingLegalSnapshot.define_singleton_method(:invoice!) { |**args| original.call(**args.merge(snapshot_version: 3)) }
      issue(details: @details.except(:declarations))
    ensure
      BillingLegalSnapshot.define_singleton_method(:invoice!, original)
    end
    assert_raises(BillingWorkflow::Invalid) { credit(invoice:, declarations: @details[:declarations]) }
    declarations = @details[:declarations].merge(gaec: { status: "approved", confirmed: true, capital_nature: "variable" })
    document = credit(invoice:, declarations:)
    assert_equal invoice.legal_snapshot.fetch("issuer"), document.legal_snapshot.fetch("issuer")
    assert_equal "Capital variable : 1000 EUR", document.legal_snapshot.dig("issuer", "capital")
    assert_equal({ "status" => "approved", "confirmed" => true, "capital_nature" => "variable" },
      document.legal_snapshot.dig("declarations", "gaec"))
    text = context { PDF::Reader.new(StringIO.new(BillingDocumentPdf.render(document: document).pdf)).pages.map(&:text).join("\n") }
    assert_includes text, "1 000,00 € (capital variable)"
    assert_equal "Capital variable : 1000 EUR", context { invoice.reload.legal_snapshot.dig("issuer", "capital") }
  end

  [ 1, 2, 3 ].each do |version|
    test "version #{version} credit retries do not infer a new intention" do
      details = @details.except(:declarations).deep_dup
      if version < 3
        details.delete(:exemption_confirmations)
        details[:payment] = { due_on: "2099-01-01", discount_conditions: "No discount",
          late_penalty_rate: "10%", recovery_indemnity_cents: 4000 }
        details[:operation][:deliveries].first.delete(:purchase_order_status)
        details[:operation][:deliveries].first.delete(:fee)
        details[:operation][:deliveries].first.delete(:purchase_order_references) if version == 1
      end
      original_invoice_method = BillingLegalSnapshot.method(:invoice!)
      invoice = begin
        BillingLegalSnapshot.define_singleton_method(:invoice!) { |**args| original_invoice_method.call(**args.merge(snapshot_version: version)) }
        with_historical_renderer(version) { issue(details:) }
      ensure
        BillingLegalSnapshot.define_singleton_method(:invoice!, original_invoice_method)
      end
      original_credit_method = BillingLegalSnapshot.method(:credit!)
      key = SecureRandom.uuid
      document = begin
        BillingLegalSnapshot.define_singleton_method(:credit!) { |**args| original_credit_method.call(**args.merge(snapshot_version: version)) }
        with_historical_renderer(version) { credit(invoice:, key:, intention: nil) }
      ensure
        BillingLegalSnapshot.define_singleton_method(:credit!, original_credit_method)
      end
      assert_equal version, document.legal_snapshot.fetch("version")
      assert_not document.legal_snapshot.key?("credit_intention")
      bytes = context { BillingDocumentFile.find_by!(billing_document: document, kind: "synthetic_original_pdf").verified_bytes! }
      assert_equal document.id, without_regeneration { credit(invoice:, key:, intention: nil) }.id
      assert_equal bytes, context { BillingDocumentFile.find_by!(billing_document: document, kind: "synthetic_original_pdf").verified_bytes! }
      assert_raises(BillingWorkflow::Invalid) { credit(invoice:, key:, intention: "refund") }
    end
  end

  def next_number
    context { @issuer.reload.next_number }
  end

  def sources
    context { [ @version.reload.snapshot.deep_dup, @note.reload.snapshot.deep_dup ] }
  end

  test "invoice and credit freeze legal details without changing their sources" do
    before_sources = sources
    invoice = issue
    expected = @details.deep_stringify_keys
    assert_equal expected.fetch("issuer"), invoice.legal_snapshot.fetch("issuer")
    assert_equal expected.fetch("customer"), invoice.legal_snapshot.fetch("customer").except("billing_address")
    assert_equal @address.address, invoice.legal_snapshot.dig("customer", "billing_address")
    assert_equal expected.fetch("payment").except("deadlines"), invoice.legal_snapshot.fetch("payment").except("deadlines")
    assert_equal @customer.payment_terms, invoice.legal_snapshot.dig("payment", "deadlines", 0, "source_payment_terms")
    assert_equal expected.fetch("operation").except("deliveries"), invoice.legal_snapshot.fetch("operation").except("deliveries")
    assert_equal @note.delivered_at.iso8601(6), invoice.legal_snapshot.dig("operation", "deliveries", 0, "delivered_at")
    assert_equal @seller.id, invoice.legal_snapshot.fetch("confirmed_by_id")
    assert_equal before_sources, sources

    credit_document = credit(invoice: invoice)
    assert_equal invoice.id, credit_document.original_invoice_id
    %w[issuer customer operation payment].each do |section|
      assert_equal invoice.legal_snapshot.fetch(section), credit_document.reload.legal_snapshot.fetch(section)
    end
    assert_equal before_sources, sources
    assert_equal 3, next_number
  end

  test "missing legal fields are rejected before consuming a number" do
    fields = {
      issuer: %i[name address billing_address siren siret vat_number legal_form registration capital],
      customer: %i[name address siren billing_address_id],
      payment: %i[due_on deadlines discount late_penalty recovery_indemnity_cents],
      operation: %i[category domestic vat_on_debits deliveries]
    }
    before_sources = sources
    fields.each do |section, names|
      names.each do |name|
        details = @details.deep_dup
        details.fetch(section).delete(name)
        assert_raises(BillingWorkflow::Invalid, "#{section}.#{name}") { issue(details: details) }
        assert_equal 1, next_number, "#{section}.#{name} consumed a number"
      end
    end
    assert_equal before_sources, sources
  end

  test "new documents cannot omit the legal snapshot at the database boundary" do
    invoice = issue
    attributes = invoice.attributes.except("id", "created_at", "updated_at")
    attributes.merge!("number" => 999, "request_key" => SecureRandom.uuid, "legal_snapshot" => nil)
    error = assert_raises(ActiveRecord::StatementInvalid) do
      BillingDocument.transaction(requires_new: true) { context { BillingDocument.insert_all!([ attributes ]) } }
    end
    assert_equal "billing_document_legal_snapshot", error.cause.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME)
  end

  test "invalid date and unconfirmed domestic scope cannot consume a number" do
    bad_date = @details.deep_dup
    bad_date[:payment][:due_on] = "2026-02-30"
    no_scope = @details.deep_dup
    no_scope[:operation][:domestic] = false
    bad_siret = @details.deep_dup
    bad_siret[:issuer][:siret] = "98765432100001"
    [ bad_date, no_scope, bad_siret ].each do |details|
      assert_raises(BillingWorkflow::Invalid) { issue(details:) }
      assert_equal 1, next_number
    end
  end

  test "structured payment terms reject incomplete and inconsistent declarations before numbering" do
    invalid = []
    details = @details.deep_dup
    details[:payment][:deadlines].first[:latest_due_on] = "2098-12-31"
    invalid << details
    details = @details.deep_dup
    details[:payment][:deadlines].first[:source_terms_confirmed] = false
    invalid << details
    details = @details.deep_dup
    details[:payment][:discount] = { kind: "percentage", rate_percent: "5", base: "invoice_ht", until_on: "2099-01-01" }
    invalid << details
    details = @details.deep_dup
    details[:payment][:late_penalty][:rate_percent] = "not-a-rate"
    invalid << details
    invalid.each do |value|
      assert_raises(BillingWorkflow::Invalid) { issue(details: value) }
      assert_equal 1, next_number
    end

    details = @details.deep_dup
    details[:payment][:discount] = { kind: "percentage", rate_percent: "2.5", base: "invoice_ht", until_on: "2098-12-31" }
    details[:payment][:late_penalty] = { kind: "ecb_plus_10_points", validation_reference: "Synthetic evidence" }
    invoice = issue(details:)
    snapshot = invoice.legal_snapshot.deep_dup
    context { @customer.update!(payment_terms: "Changed after order") }
    assert_equal "Synthetic terms", snapshot.dig("payment", "deadlines", 0, "source_payment_terms")
    assert_equal snapshot, context { invoice.reload.legal_snapshot }
    text = context { PDF::Reader.new(StringIO.new(BillingDocumentPdf.render(document: invoice).pdf)).pages.map(&:text).join("\n") }
    assert_includes text, "2,5 % du total HT"
    assert_includes text, "BCE"
    assert_includes text, "en cas de retard"
  end

  test "an absent historical payment-terms declaration does not require confirmation" do
    details = @details.deep_dup
    details[:payment][:deadlines].first[:source_terms_confirmed] = nil
    deliveries = @version.snapshot.fetch("deliveries").deep_dup
    deliveries.first.fetch("content").fetch("professional").delete("payment_terms")
    snapshot = context do
      BillingLegalSnapshot.invoice!(details:, issuer: { "legal_identity" => @issuer.legal_identity },
        customer: @customer, deliveries:, actor: @seller, fiscal: { "lines" => [], "fees" => [] })
    end
    assert_nil snapshot.dig("payment", "deadlines", 0, "source_payment_terms")
    assert_nil snapshot.dig("payment", "deadlines", 0, "source_terms_confirmed")
  end

  test "buyer purchase order references must be declared and are frozen on the specimen" do
    before_sources = sources
    [ nil, "PO-123", [ "" ], [ "PO-123", "PO-123" ] ].each do |references|
      details = @details.deep_dup
      details[:operation][:deliveries].first[:purchase_order_references] = references
      assert_raises(BillingWorkflow::Invalid) { issue(details:) }
      assert_equal 1, next_number
    end
    missing = @details.deep_dup
    missing[:operation][:deliveries].first.delete(:purchase_order_references)
    assert_raises(BillingWorkflow::Invalid) { issue(details: missing) }
    assert_equal 1, next_number

    details = @details.deep_dup
    details[:operation][:deliveries].first[:purchase_order_references] = [ "PO-123", "PO-456" ]
    details[:operation][:deliveries].first[:purchase_order_status] = "present"
    key = SecureRandom.uuid
    invoice = issue(details:, key:)
    assert_equal [ "PO-123", "PO-456" ], invoice.legal_snapshot.dig("operation", "deliveries", 0, "purchase_order_references")
    text = context { PDF::Reader.new(StringIO.new(BillingDocumentPdf.render(document: invoice).pdf)).pages.map(&:text).join("\n") }
    assert_includes text, "PO-123"
    assert_includes text, "PO-456"
    assert_equal invoice.id, issue(details:, key:).id
    details[:operation][:deliveries].first[:purchase_order_references] = [ "PO-789" ]
    assert_raises(BillingWorkflow::Invalid) { issue(details:, key:) }
    assert_equal 2, next_number
    assert_equal before_sources, sources
  end

  test "request parsing preserves explicitly declared buyer purchase order references" do
    parser = Seller::BillingRequestsController.new
    [ [], [ "PO-123", "PO-456" ] ].each do |references|
      details = @details.deep_dup
      details[:operation][:deliveries].first[:purchase_order_references] = references
      details[:operation][:deliveries].first[:purchase_order_status] = references.empty? ? "none" : "present"
      parsed = parser.send(:legal_details_parameter!, ActionController::Parameters.new(details))
      assert_equal references, parsed.dig(:operation, :deliveries, 0, :purchase_order_references)
    end
    malformed = @details.deep_dup
    malformed[:operation][:deliveries].first[:purchase_order_references] = [ { reference: "PO-123" } ]
    assert_raises(ActionController::BadRequest) do
      parser.send(:legal_details_parameter!, ActionController::Parameters.new(malformed))
    end
    encoded_empty = @details.deep_dup
    encoded_empty[:operation][:deliveries].first[:purchase_order_references] = [ "" ]
    parsed = parser.send(:legal_details_parameter!, ActionController::Parameters.new(encoded_empty))
    assert_empty parsed.dig(:operation, :deliveries, 0, :purchase_order_references)
    encoded_empty[:operation][:deliveries].first.delete(:purchase_order_status)
    assert_raises(ActionController::BadRequest) do
      parser.send(:legal_details_parameter!, ActionController::Parameters.new(encoded_empty))
    end
  end

  [ 1, 2 ].each do |version|
    test "version #{version} retries retain the original snapshot without permitting new legacy invoices" do
      details = @details.deep_dup
      details.delete(:exemption_confirmations)
      details.delete(:declarations)
      details[:payment] = { due_on: "2099-01-01", discount_conditions: "No discount",
        late_penalty_rate: "10%", recovery_indemnity_cents: 4000 }
      details[:operation][:deliveries].first.delete(:purchase_order_references) if version == 1
      details[:operation][:deliveries].first.delete(:purchase_order_status)
      details[:operation][:deliveries].first.delete(:fee)
      key = SecureRandom.uuid
      original = BillingLegalSnapshot.method(:invoice!)
      invoice = begin
        BillingLegalSnapshot.define_singleton_method(:invoice!) { |**args| original.call(**args.merge(snapshot_version: version)) }
        with_historical_renderer(version) { issue(details:, key:) }
      ensure
        BillingLegalSnapshot.define_singleton_method(:invoice!, original)
      end
      snapshot = invoice.legal_snapshot.deep_dup
      assert_equal version, snapshot.fetch("version")
      bytes = context { BillingDocumentFile.find_by!(billing_document: invoice, kind: "synthetic_original_pdf").verified_bytes! }
      assert_equal invoice.id, without_regeneration { issue(details:, key:) }.id
      assert_equal bytes, context { BillingDocumentFile.find_by!(billing_document: invoice, kind: "synthetic_original_pdf").verified_bytes! }
      assert_equal snapshot, context { invoice.reload.legal_snapshot }
      changed = details.deep_dup
      changed[:payment][:late_penalty_rate] = "11%"
      assert_raises(BillingWorkflow::Invalid) { issue(details: changed, key:) }
      assert_raises(BillingWorkflow::Invalid) { issue(details:, key: SecureRandom.uuid) }
      assert_equal 2, next_number
      parsed = Seller::BillingRequestsController.new.send(:legal_details_parameter!, ActionController::Parameters.new(details))
      assert_equal details, parsed
    end
  end

  test "legal snapshots reject SQL updates and leave sources unchanged" do
    before_sources = sources
    invoice = issue
    credit_document = credit(invoice: invoice)
    [ invoice, credit_document ].each do |document|
      snapshot = document.reload.legal_snapshot.deep_dup
      assert_raises(ActiveRecord::StatementInvalid) do
        BillingDocument.transaction(requires_new: true) do
          context { BillingDocument.where(id: document.id).update_all(legal_snapshot: { "issuer" => "changed" }) }
        end
      end
      assert_equal snapshot, context { document.reload.legal_snapshot }
    end
    assert_equal before_sources, sources
  end

  test "another customer's billing address is rejected before numbering" do
    other_address = context do
      other = ProfessionalCustomer.create!(name: "Other synthetic customer")
      other.professional_addresses.create!(shop: @shop, purpose: "billing", address: @address.address)
    end
    details = @details.deep_dup
    details[:customer][:billing_address_id] = other_address.id
    before_sources = sources
    assert_raises(BillingWorkflow::Invalid, Pundit::NotAuthorizedError) { issue(details: details) }
    assert_equal 1, next_number
    assert_equal before_sources, sources
  end

  test "issuer and customer names must match the source snapshots before numbering" do
    %i[issuer customer].each do |section|
      details = @details.deep_dup
      details[section][:name] = "Changed synthetic name"
      assert_raises(BillingWorkflow::Invalid) { issue(details: details) }
      assert_equal 1, next_number
    end
  end

  test "changed credit identity is rejected before numbering" do
    invoice = issue
    original_snapshot = invoice.reload.legal_snapshot.deep_dup
    before_sources = sources
    %i[issuer customer].each do |section|
      confirmation = @details.slice(:issuer, :customer).deep_dup
      confirmation[section][:name] = "Changed synthetic name"
      assert_raises(BillingWorkflow::Invalid) { credit(invoice: invoice, confirmation: confirmation) }
      assert_equal 2, next_number
    end
    assert_equal original_snapshot, invoice.reload.legal_snapshot
    assert_equal before_sources, sources
  end

  test "pdf keeps frozen identity after source edits and a new credit is blocked" do
    invoice = issue
    credit_document = credit(invoice:)
    texts = [ invoice, credit_document ].map do |document|
      result = context { BillingDocumentPdf.render(document:) }
      PDF::Reader.new(StringIO.new(result.pdf)).pages.map(&:text).join("\n")
    end
    texts.each do |text|
      assert_includes text, @address.address
      assert_includes text, @details.dig(:issuer, :address)
      assert_includes text, @details.dig(:issuer, :billing_address)
      assert_includes text, @details.dig(:customer, :siren)
      assert_includes text, @details.dig(:operation, :deliveries).first.fetch(:address)
    end
    assert_includes texts.last, I18n.l(invoice.issued_on)
    context do
      @customer.update!(name: "Changed synthetic customer")
      @address.update!(archived_at: Time.current)
    end
    assert_raises(BillingWorkflow::Invalid) { credit(invoice:) }
    assert_equal 3, next_number
    [ invoice, credit_document ].zip(texts).each do |document, before|
      result = context { BillingDocumentPdf.render(document:) }
      assert_equal before, PDF::Reader.new(StringIO.new(result.pdf)).pages.map(&:text).join("\n")
    end
  end

  test "identical retries keep their number and changed legal details cannot reuse a key" do
    issue_key = SecureRandom.uuid
    invoice = issue(key: issue_key)
    assert_equal invoice.id, issue(key: issue_key).id
    changed = @details.deep_dup
    changed[:payment][:late_penalty][:validation_reference] = "Different synthetic terms"
    assert_raises(BillingWorkflow::Invalid) { issue(details: changed, key: issue_key) }
    assert_equal 2, next_number

    credit_key = SecureRandom.uuid
    credit_document = credit(invoice: invoice, key: credit_key)
    assert_equal credit_document.id, credit(invoice: invoice, key: credit_key).id
    changed_identity = @details.slice(:issuer, :customer).deep_dup
    changed_identity[:customer][:name] = "Changed synthetic customer"
    assert_raises(BillingWorkflow::Invalid) { credit(invoice: invoice, confirmation: changed_identity, key: credit_key) }
    assert_equal 3, next_number
  end

  test "concurrent address archive commits before issuance" do
    locked = Queue.new
    release = Queue.new
    started = Queue.new
    result = Queue.new
    archiver = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do |connection|
        ProfessionalAddress.transaction do
          ActsAsTenant.with_tenant(@shop) { ProfessionalAddress.find(@address.id).update!(archived_at: Time.current) }
          locked << connection.select_value("SELECT pg_backend_pid()").to_i
          Timeout.timeout(10) { release.pop }
        end
      end
    end
    reader = nil
    begin
      holder_pid = Timeout.timeout(10) { locked.pop }
      reader = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          started << connection.select_value("SELECT pg_backend_pid()").to_i
          issue
          result << :issued
        rescue BillingWorkflow::Invalid => error
          result << error.code
        end
      end
      reader_pid = Timeout.timeout(10) { started.pop }
      Timeout.timeout(10) do
        loop do
          blocked = ActiveRecord::Base.connection.select_value(
            "SELECT #{Integer(holder_pid)} = ANY(pg_blocking_pids(#{Integer(reader_pid)}))"
          )
          break if blocked

          sleep 0.02
        end
      end
      release << true
      assert_equal :legal_data_incomplete, Timeout.timeout(10) { result.pop }
      assert_equal 1, next_number
    ensure
      release << true
      [ archiver, reader ].compact.each { |thread| assert thread.join(10), "worker did not finish" }
    end
  end
end
