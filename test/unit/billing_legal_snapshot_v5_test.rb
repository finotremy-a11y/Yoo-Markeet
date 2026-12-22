require "minitest/autorun"
require "active_support/all"
require "ostruct"
require "pathname"
require "prawn"
require "pdf/reader"
require_relative "../../app/services/billing_fresh_produce_due_date"
require_relative "../../app/services/billing_b2b_fresh_produce_payment"
require_relative "../../app/services/billing_workflow"
require_relative "../../app/services/billing_legal_snapshot"
require_relative "../../app/services/billing_document_pdf"
require_relative "../../app/services/exact_quantity"
require_relative "../../app/services/unit_of_measure"

unless defined?(Rails)
  module Rails
    def self.root = Pathname.new(File.expand_path("../..", __dir__))
  end
end

class BillingLegalSnapshotV5Test < Minitest::Test
  def setup
    I18n.load_path << Rails.root.join("config/locales/invoicing.fr.yml").to_s
    I18n.backend.store_translations(:fr, date: { formats: { default: "%d/%m/%Y" } })
    I18n.locale = :fr
    @actor = OpenStruct.new(id: 7)
    @deliveries = [ 1, 2 ].map do |id|
      { "note_id" => id, "delivered_at" => "2026-12-#{id == 1 ? '05' : '15'}T10:00:00+01:00",
        "content" => { "professional" => { "name" => "Client", "payment_terms" => "Conditions" }, "fee_cents" => 0 } }
    end
    @result = calculate
    @identity = {
      "issuer" => { "name" => "Ferme", "address" => "Adresse", "billing_address" => "Adresse", "siren" => "123456789",
        "siret" => "12345678900001", "vat_number" => "FR123", "legal_form" => "SARL", "registration" => "RCS", "capital" => "100 €" },
      "customer" => { "name" => "Client", "address" => "Adresse client", "siren" => "987654321",
        "billing_address_id" => 1, "billing_address" => "Adresse client" }
    }
    @details = {
      issuer: @identity.fetch("issuer").symbolize_keys,
      customer: @identity.fetch("customer").except("billing_address").symbolize_keys,
      payment: { due_on: @result.due_on.iso8601, recovery_indemnity_cents: 4000,
        deadlines: @result.deadlines.map { |d| { note_id: d["note_id"], latest_due_on: d["initial_due_on"],
          validation_reference: "Référence", source_terms_confirmed: true } },
        discount: { kind: "none" }, late_penalty: { kind: "ecb_plus_10_points", validation_reference: "Référence" } },
      operation: { category: "goods", domestic: true, vat_on_debits: false,
        deliveries: @deliveries.map { |d| { note_id: d["note_id"], address: "Adresse livraison",
          purchase_order_references: [], purchase_order_status: "none", fee: nil } } },
      exemption_confirmations: [], declarations: { transaction: "french_domestic_non_reverse_charge",
        customer_vat_number: nil, gaec: { status: "not_gaec" } }
    }
  end

  def calculate(issued_at: "2027-01-20T10:00:00+01:00", late: true, second_without_contract: false)
    entries = @deliveries.map do |delivery|
      instant = Time.iso8601(delivery.fetch("delivered_at"))
      { note_id: delivery["note_id"], actual_at: instant, actual_offset_seconds: instant.utc_offset,
        location: { zone: "Europe/Paris", territory: "metropolitan_france", confirmed: true, reference: "Lieu" },
        eligibility: { confirmed: true, reference: "Produits" },
        contract: { kind: second_without_contract && delivery["note_id"] == 2 ? "none" : "date",
          due_on: second_without_contract && delivery["note_id"] == 2 ? nil : Date.new(2027, 1, 2),
          confirmed: true, reference: "Contrat" } }
    end
    BillingB2bFreshProducePayment.call(deliveries: entries, issued_at: Time.iso8601(issued_at),
      fiscal_year: { starts_on: Date.new(2027, 1, 1), confirmed: true, reference: "Exercice" },
      late_approval: late ? { confirmed: true, reason: "Motif interne secret" } : nil, actor_id: 7)
  end

  def invoice(details: @details, result: @result, version: 5)
    with_identity do
      BillingLegalSnapshot.invoice!(details:, issuer: {}, customer: nil, deliveries: @deliveries, actor: @actor,
        fiscal: { "lines" => [], "fees" => [] }, snapshot_version: version, fresh_payment: result)
    end
  end

  def with_identity(identity = @identity)
    original = BillingLegalSnapshot.method(:identity!)
    BillingLegalSnapshot.define_singleton_method(:identity!) { |**| identity.deep_dup }
    yield
  ensure
    BillingLegalSnapshot.define_singleton_method(:identity!, original)
    BillingLegalSnapshot.singleton_class.send(:private, :identity!)
  end

  def test_snapshot_copies_result_and_preserves_input_dates
    snapshot = invoice
    fresh = snapshot.dig("payment", "fresh_produce")
    assert_equal @result.issued_at, fresh["issued_at"]
    assert_equal "2027-01-20", fresh["due_on"]
    assert_equal "2027-01-02", fresh["deadlines"].first["initial_due_on"]
    assert_equal "2027-01-09", fresh["deadlines"].first["legal_due_on"]
    assert_equal "Europe/Paris", fresh["deadlines"].first["delivery_zone"]
    assert_equal "metropolitan_france", fresh["deadlines"].first["delivery_territory"]
    assert_equal [ 1, 2 ], fresh.dig("accounting_notice", "prior_exercise_note_ids")
    refute_same @result.deadlines, fresh["deadlines"]
    fresh["deadlines"].first["contract_reference"].replace("Autre")
    assert_equal "Contrat", @result.deadlines.first["contract_reference"]
  end

  def test_snapshot_rejects_missing_or_incorrect_delivery_provenance
    invalid = [
      ->(entry) { entry.delete("delivery_zone") },
      ->(entry) { entry.delete("delivery_territory") },
      ->(entry) { entry["delivery_zone"] = "Europe/London" },
      ->(entry) { entry["delivery_territory"] = "overseas_france" },
      ->(entry) { entry["delivery_territory"] = nil },
      ->(entry) { entry["unexpected"] = "value" }
    ]
    invalid.each do |alter|
      deadlines = @result.deadlines.deep_dup
      alter.call(deadlines.last)
      assert_raises(BillingWorkflow::Invalid) { invoice(result: @result.with(deadlines:)) }
    end
  end

  def test_rejects_mismatches_and_keeps_v4_overdue_guard
    invalid = []
    value = @details.deep_dup; value[:payment][:due_on] = "2027-01-19"; invalid << value
    value = @details.deep_dup; value[:payment][:deadlines].first[:latest_due_on] = "2027-01-01"; invalid << value
    value = @details.deep_dup; value[:payment][:deadlines].last[:note_id] = 1; invalid << value
    value = @details.deep_dup; value[:payment][:deadlines].first[:source_terms_confirmed] = false; invalid << value
    invalid.each { |details| assert_raises(BillingWorkflow::Invalid) { invoice(details:) } }
    assert_raises(BillingWorkflow::Invalid) { invoice(result: @result.with(late_approval: nil)) }
    assert_raises(BillingWorkflow::Invalid) { invoice(result: @result.with(payable_on_receipt: false)) }
    assert_raises(BillingWorkflow::Invalid) { invoice(result: @result.with(deadlines: [ @result.deadlines.first ])) }
    assert_raises(BillingWorkflow::Invalid) { invoice(result: nil, version: 4) }
    assert_raises(BillingWorkflow::Invalid) { invoice(version: 4) }
  end

  def test_on_time_result_has_no_late_approval
    result = calculate(issued_at: "2027-01-01T10:00:00+01:00", late: false)
    details = @details.deep_dup
    details[:payment][:due_on] = result.due_on.iso8601
    fresh = invoice(details:, result:).dig("payment", "fresh_produce")
    refute fresh["payable_on_receipt"]
    assert_nil fresh["late_approval"]
    legacy = invoice(details:, result: nil, version: 4)
    assert_equal 4, legacy["version"]
    refute legacy["payment"].key?("fresh_produce")
  end

  def test_overdue_exception_only_applies_to_the_past_deadlines
    result = calculate(issued_at: "2027-01-10T10:00:00+01:00", second_without_contract: true)
    details = @details.deep_dup
    details[:payment][:due_on] = result.due_on.iso8601
    details[:payment][:deadlines].last[:latest_due_on] = "2027-01-19"
    assert_equal [ "2027-01-02", "2027-01-19" ],
      invoice(details:, result:).dig("payment", "deadlines").map { |entry| entry["latest_due_on"] }
  end

  def test_historical_versions_keep_their_invoice_and_credit_contracts
    (1..4).each do |version|
      details = @details.deep_dup
      details.delete(:declarations) if version < 4
      details.delete(:exemption_confirmations) if version < 3
      if version < 3
        details[:payment] = { due_on: "2027-01-02", discount_conditions: "Néant",
          late_penalty_rate: "10 %", recovery_indemnity_cents: 4000 }
        details[:operation][:deliveries].each do |delivery|
          delivery.delete(:purchase_order_status)
          delivery.delete(:fee)
          delivery.delete(:purchase_order_references) if version == 1
        end
      else
        details[:payment][:due_on] = "2027-01-02"
      end
      original = invoice(details:, result: nil, version:)
      assert_equal version, original["version"]
      document = OpenStruct.new(legal_snapshot: original)
      args = { confirmation: details.slice(:issuer, :customer), invoice: document, issuer: {}, customer: nil,
        actor: @actor, snapshot_version: version }
      args[:credit_intention] = "refund" if version == 4
      with_identity { assert_equal version, BillingLegalSnapshot.credit!(**args)["version"] }
    end
  end

  def test_credit_keeps_independent_payment_and_requires_intention
    original = invoice
    before = original.deep_dup
    document = OpenStruct.new(legal_snapshot: original)
    args = { confirmation: @details.slice(:issuer, :customer), invoice: document, issuer: {}, customer: nil,
      actor: @actor, snapshot_version: 5 }
    with_identity do
      credit = BillingLegalSnapshot.credit!(**args, credit_intention: "refund")
      assert_equal original["payment"], credit["payment"]
      assert_equal "Europe/Paris", credit.dig("payment", "fresh_produce", "deadlines", 0, "delivery_zone")
      assert_equal "metropolitan_france", credit.dig("payment", "fresh_produce", "deadlines", 0, "delivery_territory")
      credit["payment"]["fresh_produce"]["deadlines"].first["initial_due_on"] = "2020-01-01"
      assert_equal "2027-01-02", original.dig("payment", "fresh_produce", "deadlines", 0, "initial_due_on")
      assert_equal before, original
      assert_raises(BillingWorkflow::Invalid) { BillingLegalSnapshot.credit!(**args) }
    end
    changed = @identity.deep_dup
    changed["customer"]["name"] = "Autre"
    with_identity(changed) do
      assert_raises(BillingWorkflow::Invalid) { BillingLegalSnapshot.credit!(**args, credit_intention: "refund") }
    end
  end

  def test_credit_version_selection_preserves_historical_replays
    (1..5).each do |version|
      document = OpenStruct.new(legal_snapshot: { "version" => version })
      assert_equal(version == 5 ? 5 : 4, BillingWorkflow.send(:credit_snapshot_version, invoice: document, existing: nil))
      (1..5).each do |existing_version|
        existing = OpenStruct.new(legal_snapshot: { "version" => existing_version })
        assert_equal existing_version, BillingWorkflow.send(:credit_snapshot_version, invoice: document, existing:)
      end
    end
    [ nil, "invalid", { "version" => 6 } ].each do |snapshot|
      document = OpenStruct.new(legal_snapshot: snapshot)
      assert_equal 4, BillingWorkflow.send(:credit_snapshot_version, invoice: document, existing: nil)
    end
  end

  def test_new_credit_rejects_incompatible_original_versions
    original = invoice
    document = OpenStruct.new(legal_snapshot: original)
    args = { confirmation: @details.slice(:issuer, :customer), invoice: document, issuer: {}, customer: nil,
      actor: @actor, credit_intention: "refund" }
    with_identity do
      error = assert_raises(BillingWorkflow::Invalid) { BillingLegalSnapshot.credit!(**args, snapshot_version: 4) }
      assert_equal :legal_data_incomplete, error.code
      [ 1, 2 ].each do |version|
        document.legal_snapshot = original.deep_dup.merge("version" => version)
        error = assert_raises(BillingWorkflow::Invalid) { BillingLegalSnapshot.credit!(**args, snapshot_version: 4) }
        assert_equal :legal_data_incomplete, error.code
      end
      document.legal_snapshot = original.deep_dup.merge("version" => 4)
      error = assert_raises(BillingWorkflow::Invalid) { BillingLegalSnapshot.credit!(**args, snapshot_version: 5) }
      assert_equal :legal_data_incomplete, error.code
      document.legal_snapshot = original.deep_dup.merge("version" => 6)
      error = assert_raises(BillingWorkflow::Invalid) { BillingLegalSnapshot.credit!(**args, snapshot_version: 4) }
      assert_equal :legal_data_incomplete, error.code
    end
  end

  def test_new_version_four_credit_accepts_version_three_and_four_invoices
    [ 3, 4 ].each do |version|
      details = @details.deep_dup
      details.delete(:declarations) if version == 3
      details[:payment][:due_on] = "2027-01-02"
      document = OpenStruct.new(legal_snapshot: invoice(details:, result: nil, version:),
        snapshot: { "deliveries" => @deliveries })
      args = { confirmation: details.slice(:issuer, :customer), invoice: document, issuer: {}, customer: nil,
        actor: @actor, credit_intention: "refund", snapshot_version: 4 }
      args[:declarations] = @details[:declarations] if version == 3
      before = document.legal_snapshot.deep_dup
      with_identity { assert_equal 4, BillingLegalSnapshot.credit!(**args).fetch("version") }
      assert_equal before, document.legal_snapshot
    end
  end

  def test_only_a_complete_new_credit_is_permitted
    line = OpenStruct.new(id: 1, quantity: BigDecimal("2"), base_cents: 200, commercial_cents: 240)
    fee = OpenStruct.new(id: 3, base_cents: 100, commercial_cents: 120)
    totals = { "base_cents" => 300, "tax_cents" => 60, "total_cents" => 360 }
    document = OpenStruct.new(fiscal_snapshot: { "totals" => totals })
    fiscal = { "lines" => [ { "original_line_id" => 1, "quantity" => "2",
      "base_cents" => 200, "commercial_cents" => 240 } ],
      "fees" => [ { "original_fee_id" => 3, "base_cents" => 100, "commercial_cents" => 120 } ],
      "totals" => totals.deep_dup }
    args = { invoice: document, original_lines: [ line ], original_fees: [ fee ], fiscal:, credits: [] }
    BillingWorkflow.send(:require_total_credit!, **args)
    without_fee = fiscal.deep_dup
    without_fee["fees"] = []
    without_fee["totals"] = { "base_cents" => 200, "tax_cents" => 40, "total_cents" => 240 }
    no_fee_invoice = OpenStruct.new(fiscal_snapshot: { "totals" => without_fee.fetch("totals") })
    BillingWorkflow.send(:require_total_credit!, **args.merge(invoice: no_fee_invoice, original_fees: [], fiscal: without_fee))

    partials = [
      fiscal.deep_dup.tap { |value| value["lines"].clear },
      fiscal.deep_dup.tap { |value| value["lines"].first["quantity"] = "1" },
      fiscal.deep_dup.tap { |value| value["lines"].first["base_cents"] = 199 },
      fiscal.deep_dup.tap { |value| value["fees"].clear },
      fiscal.deep_dup.tap { |value| value["fees"].first["commercial_cents"] = 119 },
      fiscal.deep_dup.tap { |value| value["totals"]["tax_cents"] = 59 }
    ]
    partials.each do |partial|
      error = assert_raises(BillingWorkflow::Invalid) { BillingWorkflow.send(:require_total_credit!, **args.merge(fiscal: partial)) }
      assert_equal :partial_credit_unavailable, error.code
    end
    zero_line = OpenStruct.new(id: 2, quantity: BigDecimal("1"), base_cents: 0, commercial_cents: 0)
    error = assert_raises(BillingWorkflow::Invalid) {
      BillingWorkflow.send(:require_total_credit!, **args.merge(original_lines: [ line, zero_line ]))
    }
    assert_equal :partial_credit_unavailable, error.code
    error = assert_raises(BillingWorkflow::Invalid) { BillingWorkflow.send(:require_total_credit!, **args.merge(credits: [ Object.new ])) }
    assert_equal :partial_credit_unavailable, error.code
  end

  def pdf_document(legal)
    line = { "source_note_id" => 1, "quantity" => "1", "base_cents" => 100, "tax_rate_percent" => "20",
      "commercial_cents" => 100, "item" => { "product_name" => "Pommes", "unit_code" => "kg", "price_basis" => "ht",
        "price_rule" => { "fiscal" => { "gross_unit_ht_cents" => 100, "discount_unit_ht_cents" => nil, "discount_percent" => nil } } } }
    fiscal = { "lines" => [ line, line.merge("source_note_id" => 2) ], "fees" => [], "totals" => { "rates" => [], "qualifications" => [],
      "base_cents" => 100, "tax_cents" => 20, "total_cents" => 120 } }
    OpenStruct.new(kind: "invoice", number: 1, issued_on: @result.issued_on, created_at: Time.now,
      legal_snapshot: legal, issuer_snapshot: { "legal_reference" => "ref", "legal_identity" => { "name" => "Ferme" } },
      snapshot: { "deliveries" => @deliveries }, fiscal_snapshot: fiscal)
  end

  def test_pdf_renders_v5_dates_and_never_renders_internal_approval
    legal = invoice
    doc = pdf_document(legal)
    renderer = BillingDocumentPdf.send(:new, document: doc, invoice: doc)
    text = PDF::Reader.new(StringIO.new(renderer.render.pdf)).pages.map(&:text).join("\n")
    assert_includes text, "Payable à réception"
    assert_includes text, "Facture émise après une échéance initiale."
    assert_includes text, "Date limite légale initiale : 09/01/2027"
    assert_includes text, "Date limite légale initiale : 19/01/2027"
    assert_includes text, "Date limite légale de paiement dépassée avant émission."
    assert_includes text, "Échéance contractuelle initiale : 02/01/2027"
    assert_includes text, "Échéance initiale retenue : 02/01/2027"
    refute_includes text, "Plafond légal de paiement non dépassé à l’émission."
    refute_includes text, "Motif interne secret"
    legal["payment"]["fresh_produce"]["deadlines"].first["contract_due_on"] = "invalid"
    assert_includes assert_raises(BillingDocumentPdf::MissingData) { renderer.render }.fields, :fresh_produce
    legal["payment"]["fresh_produce"]["deadlines"].clear
    assert_includes assert_raises(BillingDocumentPdf::MissingData) { renderer.render }.fields, :fresh_produce
  end

  def test_pdf_contract_overdue_before_legal_deadlines_does_not_claim_late_issuance
    result = calculate(issued_at: "2027-01-05T10:00:00+01:00")
    details = @details.deep_dup
    details[:payment][:due_on] = result.due_on.iso8601
    doc = pdf_document(invoice(details:, result:))
    doc.issued_on = result.issued_on
    text = PDF::Reader.new(StringIO.new(BillingDocumentPdf.send(:new, document: doc, invoice: doc).render.pdf))
      .pages.map(&:text).join("\n")

    assert_includes text, "Payable à réception"
    assert_includes text, "Date limite légale initiale : 09/01/2027"
    assert_includes text, "Échéance contractuelle initiale : 02/01/2027"
    assert_includes text, "Échéance contractuelle dépassée avant émission."
    assert_includes text, "Plafond légal de paiement non dépassé à l’émission."
    refute_includes text, "Date limite légale de paiement dépassée avant émission."
    assert_includes text, "Échéance initiale retenue : 02/01/2027"
    refute_includes text, "Facture émise après une échéance initiale."
  end

  def test_pdf_v5_shows_frozen_delivery_date_on_each_product_and_fee_row
    legal = invoice
    legal.fetch("operation").fetch("deliveries").first["fee"] = { "kind" => "accessory", "description" => "Emballage" }
    item = { "product_name" => "Pommes", "unit_code" => "kg", "price_basis" => "ht",
      "price_rule" => { "fiscal" => { "gross_unit_ht_cents" => 100, "discount_unit_ht_cents" => nil, "discount_percent" => nil } } }
    line = { "source_note_id" => 1, "quantity" => "1", "base_cents" => 100, "tax_rate_percent" => "20",
      "commercial_cents" => 100, "item" => item }
    fee = { "source_note_id" => 1, "base_cents" => 50, "tax_rate_percent" => "20",
      "commercial_cents" => 50, "item" => { "price_basis" => "ht" } }
    fiscal = { "lines" => [ line, line.merge("item" => item.merge("product_name" => "Poires")),
      line.merge("source_note_id" => 2) ], "fees" => [ fee ],
      "totals" => { "rates" => [], "qualifications" => [], "base_cents" => 350, "tax_cents" => 70, "total_cents" => 420 } }
    doc = OpenStruct.new(kind: "invoice", number: 1, issued_on: @result.issued_on, created_at: Time.now,
      legal_snapshot: legal, issuer_snapshot: { "legal_reference" => "ref", "legal_identity" => { "name" => "Ferme" } },
      snapshot: { "deliveries" => @deliveries.deep_dup }, fiscal_snapshot: fiscal)
    doc.snapshot.fetch("deliveries").first["delivered_at"] = "2026-12-06T10:00:00+01:00"
    original = [ legal.deep_dup, fiscal.deep_dup ]
    renderer = BillingDocumentPdf.send(:new, document: doc, invoice: doc)
    text = PDF::Reader.new(StringIO.new(renderer.render.pdf)).pages.map(&:text).join("\n")

    assert_equal 4, text.scan("Date de remise : 05/12/2026").size
    assert_equal 2, text.scan("Date de remise : 15/12/2026").size
    assert_includes text, "Pommes"
    assert_includes text, "Poires"
    assert_includes text, "Emballage"
    refute_includes text, "06/12/2026"
    apples = text.index("Pommes")
    pears = text.index("Poires")
    packaging = text.index("Emballage")
    next_note = text.index("BL — identifiant 2")
    assert_includes text[apples...pears], "Date de remise : 05/12/2026"
    assert_includes text[pears...packaging], "Date de remise : 05/12/2026"
    assert_includes text[packaging...next_note], "Date de remise : 05/12/2026"
    assert_equal original, [ legal, fiscal ]

    doc.legal_snapshot = legal.deep_dup
    doc.legal_snapshot["version"] = 4
    historical = PDF::Reader.new(StringIO.new(renderer.render.pdf)).pages.map(&:text).join("\n")
    assert_equal 1, historical.scan("Date de remise : 05/12/2026").size
    assert_equal 1, historical.scan("Date de remise : 15/12/2026").size

    doc.legal_snapshot = legal
    doc.fiscal_snapshot = fiscal.deep_dup
    doc.fiscal_snapshot["totals"]["rates"] = [ { "tax_rate_percent" => "20", "base_cents" => 350, "tax_cents" => 70 } ]
    links = Object.new
    def links.where(id:) = self
    def links.pluck(*) = [ [ 11, 1 ], [ 12, 1 ], [ 13, 2 ] ]
    doc.billing_invoice_lines = links
    credit_fiscal = doc.fiscal_snapshot.deep_dup
    credit_fiscal["lines"].each_with_index { |entry, index| entry["original_line_id"] = 11 + index }
    credit_fiscal["after_reduction"] = { "rates" => [ { "tax_rate_percent" => "20", "base_cents" => 0, "tax_cents" => 0 } ] }
    credit = OpenStruct.new(kind: "credit", number: 2, issued_on: @result.issued_on, created_at: Time.now,
      legal_snapshot: legal.deep_dup.merge("credit_intention" => "refund"), issuer_snapshot: doc.issuer_snapshot,
      fiscal_snapshot: credit_fiscal)
    credit_text = PDF::Reader.new(StringIO.new(BillingDocumentPdf.send(:new, document: credit, invoice: doc).render.pdf))
      .pages.map(&:text).join("\n")
    assert_equal 4, credit_text.scan("Date de remise : 05/12/2026").size
    assert_equal 2, credit_text.scan("Date de remise : 15/12/2026").size
    assert_includes credit_text, "Échéances de référence de la facture d’origine"
    refute_includes credit_text, "Payable à réception"
    refute_match(/impayé/i, credit_text)
  end
end
