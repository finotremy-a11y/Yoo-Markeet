# Check the isolated laboratory before loading the normal Rails test harness.
unless ENV["RAILS_ENV"] == "test" && ENV["BILLING_ISOLATED_TEST"] == "1" &&
    ENV["BILLING_B2B_DELIVERY_PROOF_TEST"] == "1" && ENV["BILLING_B2B_SYNTHETIC_RETENTION_TEST"] == "1" &&
    ENV["BILLING_B2B_PROOF_INTEGRATION_TEST"] == "1" && ENV["SYNTHETIC_OBJECT_STORAGE_TEST"] != "1" &&
    !ENV["ACTIVE_STORAGE_TEST_ROOT"].to_s.empty?
  raise "B2B proof integration tests require the explicitly enabled isolated laboratory"
end

require_relative "../../config/environment"
require_relative "../../lib/billing_isolated_schema_guard"
BillingIsolatedSchemaGuard.verify!
BillingB2bDeliveryProofAccess.verify!

require "test_helper"
require "pdf/reader"
require "stringio"
require "time"
require "timeout"
require_relative "../test_helpers/professional_scenario_helper"
require_relative "../test_helpers/billing_legal_test_helper"

class BillingB2bDeliveryProofIntegrationTest < ActiveSupport::TestCase
  include ProfessionalScenarioHelper
  include BillingLegalTestHelper

  self.use_transactional_tests = false
  self.fixture_table_names = []
  parallelize(workers: 1)

  def users(name)
    { one: @seed_seller, two: @seed_buyer }.fetch(name)
  end

  def enqueue_email_for_test(request)
    previous_adapter = BillingResendDeliveryJob.queue_adapter
    BillingResendDeliveryJob.queue_adapter = :test
    BillingEmailLab.enqueue_original!(actor: @seller, delivery_id: request.id)
  ensure
    BillingResendDeliveryJob.queue_adapter = previous_adapter if previous_adapter
  end

  setup do
    @previous_billing_enabled = Rails.configuration.x.billing_enabled
    @previous_fiscal_confirmation_enabled = Rails.configuration.x.fiscal_confirmation_enabled
    @previous_mail_lab_enabled = Rails.configuration.x.billing_mail_lab_enabled
    Rails.configuration.x.billing_enabled = true
    Rails.configuration.x.fiscal_confirmation_enabled = true if name.include?("export")
    Rails.configuration.x.billing_mail_lab_enabled = true if name.include?("email")
    BillingIsolatedSchemaGuard.verify!
    BillingB2bDeliveryProofAccess.verify!
    BillingB2bSyntheticIssuance.verify_access!
    BillingWorkflow.send(:require_database_guards!)
    %w[billing_b2b_delivery_proofs billing_b2b_delivery_proof_items billing_b2b_delivery_proof_events
       billing_b2b_synthetic_issuances billing_document_files].each do |table|
      raise "Missing isolated test table: #{table}" unless ActiveRecord::Base.connection.data_source_exists?(table)
    end

    Current.reset
    @seed_seller = User.create!(email_address: "proof-seller-#{SecureRandom.uuid}@example.test",
      password: "synthetic-password", email_verified_at: Time.current, seller: true)
    @seed_buyer = User.create!(email_address: "proof-buyer-#{SecureRandom.uuid}@example.test",
      password: "synthetic-password", email_verified_at: Time.current)
    build_professional_scenario
    @seller_session.update!(selected_shop_id: @shop.id, shop_context_version: 1)
    ActsAsTenant.current_tenant = @shop
    Current.session = @seller_session

    if name.include?("email")
      @contact.update!(email_address: "recipient-#{SecureRandom.hex(6)}@example.invalid")
      consented_at = Time.current - 1.minute
      BillingEmailConsentEvent.create!(shop: @shop, professional_customer: @customer, professional_contact: @contact,
        recipient_digest: Digest::SHA256.hexdigest(@contact.email_address), document_scope: "invoice_and_credit",
        event_type: "granted", effective_at: consented_at, consented_at:,
        validity_kind: "no_expiry", consent_text_version: "TEST:synthetic-v1",
        evidence_reference: "TEST:synthetic-proof", evidence_verified_at: Time.current,
        evidence_verified_by: @seller, recorded_by: @seller, request_key: SecureRandom.uuid)
    end
    @product.update!(tax_rate_percent: BigDecimal("20"), tax_treatment: "taxable")
    ProductPricing.replace_rules!(product: @product, actor: @seller, values: {
      "base" => "2.00", "base_basis" => "ht", "base_gross_ht" => "2.00",
      "professional" => "1.51", "professional_basis" => "ht", "professional_gross_ht" => "1.51"
    })
    @slot.fulfillment_point.update!(fee_cents: 0)
    @order = submit_professional_order
    deliver_professional_order(@order)
    @note = @order.reload.delivery_note
    Current.session = @seller_session

    @issuer = BillingIssuer.create!(shop: @shop, legal_reference: SecureRandom.uuid,
      legal_identity: { "name" => "Synthetic issuer" })
    BillingIssuerShop.create!(shop: @shop, billing_issuer_id: @issuer.id)
    @actual_at = (Time.current - 1.day).in_time_zone("Paris").iso8601(6)
    @month = Time.iso8601(@actual_at).in_time_zone("Paris").strftime("%Y-%m")
    @legal_details = synthetic_billing_details(customer: @customer, notes: [ @note ])
    @legal_details[:fresh_produce] = fresh_produce_details
    deadline = BillingFreshProduceDueDate.call(deliveries: [
      { note_id: @note.id, delivered_on: Time.iso8601(@actual_at).to_date, contract_due_on: :none }
    ]).due_on.iso8601
    @legal_details[:payment][:due_on] = deadline
    @legal_details[:payment][:deadlines].first[:latest_due_on] = deadline
  end

  teardown do
    Rails.configuration.x.billing_enabled = @previous_billing_enabled
    Rails.configuration.x.fiscal_confirmation_enabled = @previous_fiscal_confirmation_enabled
    Rails.configuration.x.billing_mail_lab_enabled = @previous_mail_lab_enabled
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "a reviewed synthetic proof permits preparation and links the synthetic marker to the issued document" do
    proof = record_proof
    error = assert_raises(InvoiceDraftWorkflow::InvalidSource) { prepare }
    assert_equal :delivery_proof_unverified, error.reason

    review = BillingB2bDeliveryProofWorkflow.read_for_review!(note: @note, request_key: SecureRandom.uuid)
    review_text = PDF::Reader.new(StringIO.new(review.bytes)).pages.map(&:text).join("\n")
    assert_includes review_text, "SIGNATURE FICTIVE TEST"
    assert_includes review_text, "NOTE #{@note.id}"
    assert_includes review_text, @actual_at
    @order.order_items.each do |item|
      assert_includes review_text, "ITEM #{item.id} - QUANTITY #{item.quantity.to_s('F')}"
    end
    BillingB2bDeliveryProofWorkflow.verify!(note: @note, view_event_id: review.view_event_id,
      request_key: SecureRandom.uuid)

    draft = prepare
    assert_equal [ @note.id ], draft.delivery_notes.pluck(:id)
    version = generate(draft)
    assert_equal @actual_at, version.snapshot.fetch("deliveries").sole.fetch("delivered_at")
    assert_equal @actual_at, proof.actual_at.to_time.getlocal(proof.actual_offset_seconds).iso8601(6)

    number = @issuer.reload.next_number
    document = issue(draft, version)
    assert_equal number, document.number
    assert_equal number + 1, @issuer.reload.next_number
    assert_equal @actual_at, document.legal_snapshot.dig("operation", "deliveries").sole.fetch("delivered_at")
    link = BillingDocumentDelivery.find_by!(shop_id: @shop.id, billing_document_id: document.id,
      delivery_note_id: @note.id)
    marker = BillingB2bSyntheticIssuance.find_by!(shop_id: @shop.id, delivery_note_id: @note.id)
    assert_equal link.billing_document_id, marker.billing_document_id
    assert_equal document.id, marker.billing_document_id
    refute_nil marker.marked_at
    assert_nil marker.source_detached_at

    bytes = BillingPgFileLab.read!(document:, kind: "synthetic_original_pdf")
    pages = PDF::Reader.new(StringIO.new(bytes)).pages
    refute_empty pages
    pages.each do |page|
      assert_includes page.text, "ORIGINAL SYNTHÉTIQUE — TEST — NON VALABLE"
    end
    refute BillingDocumentFile.exists?(billing_document_id: document.id, kind: "definitive_original_pdf")
  end

  test "a contest after generation refuses issuance before the numbering method is called" do
    record_proof
    review = BillingB2bDeliveryProofWorkflow.read_for_review!(note: @note, request_key: SecureRandom.uuid)
    BillingB2bDeliveryProofWorkflow.verify!(note: @note, view_event_id: review.view_event_id,
      request_key: SecureRandom.uuid)
    draft = prepare
    version = generate(draft)
    BillingB2bDeliveryProofWorkflow.contest!(note: @note, reason: "return", request_key: SecureRandom.uuid)
    before = issuance_state

    number_calls = 0
    trace = TracePoint.new(:call) do |event|
      number_calls += 1 if event.self.equal?(BillingWorkflow) && event.method_id == :take_number!
    end
    trace.enable do
      error = assert_raises(BillingWorkflow::Invalid) { issue(draft, version) }
      assert_equal :delivery_proof_unverified, error.code
    end
    assert_equal 0, number_calls
    assert_equal before, issuance_state
    assert_equal "generated", draft.reload.status
  end

  test "a late synthetic invoice requires human approval and preserves its initial deadline" do
    travel_to Time.find_zone!("Paris").local(2026, 12, 22, 23) do
      @actual_at = "2026-11-05T10:00:00.000000+01:00"
      @month = "2026-11"
      record_proof
      review = BillingB2bDeliveryProofWorkflow.read_for_review!(note: @note, request_key: SecureRandom.uuid)
      BillingB2bDeliveryProofWorkflow.verify!(note: @note, view_event_id: review.view_event_id,
        request_key: SecureRandom.uuid)
      draft = prepare
      version = generate(draft)
      @legal_details[:fresh_produce] = fresh_produce_details
      @legal_details[:payment][:due_on] = "2026-12-22"
      @legal_details[:payment][:deadlines].first[:latest_due_on] = "2026-12-10"
      before = issuance_state

      @legal_details[:fresh_produce][:deliveries].first[:contract][:confirmed] = false
      assert_equal :unknown_contract_due_date, assert_raises(BillingWorkflow::Invalid) { issue(draft, version) }.code
      assert_equal before, issuance_state
      @legal_details[:fresh_produce][:deliveries].first[:contract][:confirmed] = true
      assert_equal :legal_deadline_approval_required, assert_raises(BillingWorkflow::Invalid) { issue(draft, version) }.code
      assert_equal before, issuance_state

      @legal_details[:fresh_produce][:late_approval] = { confirmed: true, reason: "Synthetic issuance delay" }
      request_key = SecureRandom.uuid
      document = issue(draft, version, key: request_key)
      assert_equal Date.new(2026, 12, 22), document.issued_on
      payment = document.legal_snapshot.fetch("payment")
      assert_equal "2026-12-22", payment.fetch("due_on")
      fresh = payment.fetch("fresh_produce")
      assert_equal true, fresh.fetch("payable_on_receipt")
      assert_equal "2026-12-10", fresh.fetch("deadlines").sole.fetch("legal_due_on")
      assert_equal "2026-12-10", fresh.fetch("deadlines").sole.fetch("initial_due_on")
      assert_equal "Europe/Paris", fresh.fetch("deadlines").sole.fetch("delivery_zone")
      assert_equal "metropolitan_france", fresh.fetch("deadlines").sole.fetch("delivery_territory")
      assert_equal @seller.id, fresh.fetch("late_approval").fetch("confirmed_by_id")
      assert_equal "Synthetic issuance delay", fresh.fetch("late_approval").fetch("reason")
      assert_equal Time.current.to_i, Time.iso8601(fresh.fetch("late_approval").fetch("confirmed_at")).to_i
      bytes = BillingPgFileLab.read!(document:, kind: "synthetic_original_pdf")
      text = PDF::Reader.new(StringIO.new(bytes)).pages.map(&:text).join("\n")
      assert_includes text, "Payable à réception"
      assert_includes text, "10/12/2026"
      assert_includes text, "Date limite légale de paiement dépassée avant émission."
      assert_includes text, "Facture émise après une échéance initiale."
      refute_includes text, "Synthetic issuance delay"
      after = issuance_state
      travel 1.day
      assert_equal document.id, issue(draft, version, key: request_key).id
      assert_equal after, issuance_state
      @legal_details[:fresh_produce][:late_approval][:reason] = "Different synthetic reason"
      assert_equal :request_mismatch,
        assert_raises(BillingWorkflow::Invalid) { issue(draft, version, key: request_key) }.code
      assert_equal after, issuance_state
    end
  end

  test "an overdue contractual deadline requires approval without claiming a legal deadline was exceeded" do
    travel_to Time.find_zone!("Paris").local(2026, 12, 22, 10) do
      @actual_at = "2026-12-05T10:00:00.000000+01:00"
      @month = "2026-12"
      record_proof
      review = BillingB2bDeliveryProofWorkflow.read_for_review!(note: @note, request_key: SecureRandom.uuid)
      BillingB2bDeliveryProofWorkflow.verify!(note: @note, view_event_id: review.view_event_id,
        request_key: SecureRandom.uuid)
      draft = prepare
      version = generate(draft)
      @legal_details[:fresh_produce] = fresh_produce_details
      @legal_details[:fresh_produce][:deliveries].first[:contract] = {
        kind: "date", due_on: "2026-12-20", confirmed: true, reference: "Synthetic contract"
      }
      @legal_details[:payment][:due_on] = "2026-12-22"
      @legal_details[:payment][:deadlines].first[:latest_due_on] = "2026-12-20"
      before = issuance_state

      error = assert_raises(BillingWorkflow::Invalid) { issue(draft, version) }
      assert_equal :contractual_deadline_approval_required, error.code
      assert_equal before, issuance_state

      @legal_details[:fresh_produce][:late_approval] = { confirmed: true, reason: "Synthetic commercial decision" }
      document = issue(draft, version)
      fresh = document.legal_snapshot.dig("payment", "fresh_produce")
      assert_equal Date.new(2026, 12, 22), document.issued_on
      assert_equal "2026-12-22", document.legal_snapshot.dig("payment", "due_on")
      assert fresh.fetch("payable_on_receipt")
      assert_equal "2026-12-20", fresh.fetch("deadlines").sole.fetch("contract_due_on")
      assert_equal "2027-01-09", fresh.fetch("deadlines").sole.fetch("legal_due_on")
      assert_equal "2026-12-20", fresh.fetch("deadlines").sole.fetch("initial_due_on")
      assert_equal @seller.id, fresh.dig("late_approval", "confirmed_by_id")
      assert_equal "Synthetic commercial decision", fresh.dig("late_approval", "reason")
      text = PDF::Reader.new(StringIO.new(BillingPgFileLab.read!(document:, kind: "synthetic_original_pdf")))
        .pages.map(&:text).join("\n")
      assert_includes text, "Payable à réception"
      assert_includes text, "Échéance contractuelle initiale : 20/12/2026"
      assert_includes text, "Date limite légale initiale : 09/01/2027"
      assert_includes text, "Échéance contractuelle dépassée avant émission."
      assert_includes text, "Plafond légal de paiement non dépassé à l’émission."
      refute_includes text, "Date limite légale de paiement dépassée avant émission."
      refute_includes text, "Facture émise après une échéance initiale."
      refute_match(/impayé/i, text)
      refute_includes text, "Synthetic commercial decision"
    end
  end

  test "an authorized owner confirms the contractual decision through the isolated test endpoint" do
    flags = %w[BILLING_DEFINITIVE_ORIGINAL_ISSUANCE_TEST BILLING_DEFINITIVE_ORIGINAL_TEST]
    previous_flags = flags.to_h { |flag| [ flag, ENV[flag] ] }
    flags.each { |flag| ENV[flag] = "1" }
    travel_to Time.find_zone!("Paris").local(2026, 12, 22, 23) do
      @actual_at = "2026-12-05T10:00:00.000000+01:00"
      @month = "2026-12"
      record_proof
      review = BillingB2bDeliveryProofWorkflow.read_for_review!(note: @note, request_key: SecureRandom.uuid)
      BillingB2bDeliveryProofWorkflow.verify!(note: @note, view_event_id: review.view_event_id,
        request_key: SecureRandom.uuid)
      draft = prepare
      version = generate(draft)
      @legal_details[:fresh_produce] = fresh_produce_details
      @legal_details[:fresh_produce][:deliveries].first[:contract] = {
        kind: "date", due_on: "2026-12-20", confirmed: true, reference: "Synthetic contract"
      }
      @legal_details[:payment][:due_on] = "2026-12-22"
      @legal_details[:payment][:deadlines].first[:latest_due_on] = "2026-12-20"
      request = { billing_invoice: { version_id: version.id, request_key: SecureRandom.uuid, legal_details: @legal_details } }
      browser = ActionDispatch::Integration::Session.new(Rails.application)
      cookie_jar = ActionDispatch::TestRequest.create.cookie_jar
      cookie_jar.signed[:session_id] = @seller_session.id
      browser.cookies["session_id"] = cookie_jar[:session_id]
      path = "/seller/invoice_drafts/#{draft.id}/billing_invoices"
      before = issuance_state

      browser.post(path, params: request, as: :json)
      assert_equal 422, browser.response.status
      assert_equal I18n.t("billing_invoice_review.errors.review_required"), browser.response.body
      assert_equal before, issuance_state
      error = assert_raises(BillingWorkflow::Invalid) do
        BillingInvoiceReview.review!(actor: @seller, draft_id: draft.id, version_id: version.id, legal_details: @legal_details)
      end
      assert_equal :contractual_deadline_approval_required, error.code

      @legal_details[:fresh_produce][:late_approval] = { confirmed: true, reason: "Synthetic commercial decision" }
      review = BillingInvoiceReview.review!(actor: @seller, draft_id: draft.id, version_id: version.id, legal_details: @legal_details)
      browser.post("/seller/invoice_drafts/#{draft.id}/billing_review/confirm",
        params: { billing_invoice_review: { token: review.token, confirmed: "true" }, shop_context_version: 1 })
      assert_equal 200, browser.response.status
      document = BillingDocument.find_by!(invoice_draft_id: draft.id, kind: "invoice")
      assert_equal @seller.id, document.legal_snapshot.dig("payment", "fresh_produce", "late_approval", "confirmed_by_id")
      assert_equal "Synthetic commercial decision", document.legal_snapshot.dig("payment", "fresh_produce", "late_approval", "reason")
      assert_equal "2026-12-22", document.legal_snapshot.dig("payment", "due_on")
    end
  ensure
    previous_flags&.each { |flag, value| ENV[flag] = value }
  end

  test "a synthetic invoice records deliveries from a previous fiscal year" do
    travel_to Time.find_zone!("Paris").local(2027, 1, 2, 10) do
      @actual_at = "2026-12-10T10:00:00.000000+01:00"
      @month = "2026-12"
      record_proof
      review = BillingB2bDeliveryProofWorkflow.read_for_review!(note: @note, request_key: SecureRandom.uuid)
      BillingB2bDeliveryProofWorkflow.verify!(note: @note, view_event_id: review.view_event_id,
        request_key: SecureRandom.uuid)
      draft = prepare
      version = generate(draft)
      @legal_details[:fresh_produce] = fresh_produce_details
      @legal_details[:payment][:due_on] = "2027-01-09"
      @legal_details[:payment][:deadlines].first[:latest_due_on] = "2027-01-09"

      document = issue(draft, version)
      fresh = document.legal_snapshot.dig("payment", "fresh_produce")
      assert_equal false, fresh.fetch("payable_on_receipt")
      assert_equal [ @note.id ], fresh.fetch("accounting_notice").fetch("prior_exercise_note_ids")
      assert_equal "2027-01-09", document.legal_snapshot.dig("payment", "due_on")
    end
  end

  test "a total credit on a synthetic V5 invoice preserves the original and produces a synthetic PDF" do
    travel_to Time.find_zone!("Paris").local(2026, 11, 2, 10) do
      invoice = issue_credit_test_invoice
      original_attributes = invoice.attributes.deep_dup
      original_pdf = BillingPgFileLab.read!(document: invoice, kind: "synthetic_original_pdf")
      source = invoice.billing_invoice_lines.sole
      number = @issuer.reload.next_number
      credit = BillingWorkflow.credit!(**credit_arguments(invoice))

      assert_equal 5, invoice.legal_snapshot.fetch("version")
      assert_equal 5, credit.legal_snapshot.fetch("version")
      assert_equal invoice.id, credit.original_invoice_id
      assert_equal invoice.amount_cents, credit.amount_cents
      assert_equal invoice.fiscal_snapshot.fetch("totals"), credit.fiscal_snapshot.fetch("totals")
      assert_equal number, credit.number
      assert_equal number + 1, @issuer.reload.next_number
      credit_line = credit.billing_credit_lines.sole
      assert_equal source.id, credit_line.billing_invoice_line_id
      assert_equal source.quantity, credit_line.quantity
      assert_equal source.base_cents, credit_line.base_cents
      assert_equal source.commercial_cents, credit_line.commercial_cents

      pdf = BillingPgFileLab.read!(document: credit, kind: "synthetic_original_pdf")
      pages = PDF::Reader.new(StringIO.new(pdf)).pages
      refute_empty pages
      pages.each { |page| assert_includes page.text, "ORIGINAL SYNTHÉTIQUE — TEST — NON VALABLE" }
      refute BillingDocumentFile.exists?(billing_document_id: credit.id, kind: "definitive_original_pdf")
      assert_equal original_attributes, invoice.reload.attributes
      assert_equal original_pdf, BillingPgFileLab.read!(document: invoice, kind: "synthetic_original_pdf")
      before = credit.attributes.deep_dup
      assert_raises(ActiveRecord::StatementInvalid) do
        BillingDocument.transaction(requires_new: true) do
          BillingDocument.where(id: credit.id).update_all(amount_cents: credit.amount_cents + 1)
        end
      end
      assert_equal before, credit.reload.attributes
    end
  end

  test "a new partial credit on a synthetic V5 invoice is refused before numbering or archiving" do
    travel_to Time.find_zone!("Paris").local(2026, 11, 2, 10) do
      invoice = issue_credit_test_invoice
      source = invoice.billing_invoice_lines.sole
      assert_equal BigDecimal("2"), source.quantity
      item = source.data.fetch("item").deep_dup
      item["quantity"] = "1"
      item["line_total_cents"] = ProductPricing.line_total_cents(
        price_cents: item.fetch("unit_price_cents"), quantity: BigDecimal("1")
      )
      totals = BillingFiscalCalculation.items!(items: [ item ], fee_cents: 0, fee_basis: "ht").fetch("totals")
      args = credit_arguments(invoice).merge(
        lines: [ { original_line_id: source.id, quantity: "1" } ],
        expected: totals.slice("base_cents", "tax_cents", "total_cents").symbolize_keys
      )
      before = credit_test_state

      error = assert_raises(BillingWorkflow::Invalid) { BillingWorkflow.credit!(**args) }
      assert_equal :partial_credit_unavailable, error.code
      assert_equal before, credit_test_state
    end
  end

  test "a synthetic invoice preserves its proof while the order and draft copies are anonymized" do
    proof = record_proof
    review = BillingB2bDeliveryProofWorkflow.read_for_review!(note: @note, request_key: SecureRandom.uuid)
    BillingB2bDeliveryProofWorkflow.verify!(note: @note, view_event_id: review.view_event_id,
      request_key: SecureRandom.uuid)
    draft = prepare
    version = generate(draft)
    if Date.iso8601(@legal_details[:payment][:due_on]) < Time.current.in_time_zone("Paris").to_date
      @legal_details[:payment][:due_on] = Time.current.in_time_zone("Paris").to_date.iso8601
      @legal_details[:fresh_produce][:late_approval] = { confirmed: true, reason: "Synthetic issuance delay" }
    end
    document = issue(draft, version)
    note_snapshot = @note.snapshot.deep_dup
    document_snapshot = document.snapshot.deep_dup
    proof_bytes = proof.blob.download
    assert version.snapshot.fetch("deliveries").sole.fetch("content").key?("professional")
    months = RetentionPolicy.for("orders").duration_months
    at = @note.order_event.created_at + months.months + 1.day

    RetentionPurge.new(at).orders(nil)

    assert @order.reload.anonymized_at?
    assert_nil @order.user_id
    assert_nil @order.professional_customer_id
    assert_nil draft.reload.professional_customer_id
    assert version.reload.redacted_at?
    refute version.snapshot.fetch("deliveries").sole.fetch("content").key?("professional")
    assert_equal note_snapshot, @note.reload.snapshot
    assert_nil @note.professional_customer_id
    assert_nil @note.anonymized_at
    assert_equal document_snapshot, document.reload.snapshot
    assert_equal proof_bytes, proof.reload.blob.download
    assert BillingB2bSyntheticIssuance.find_by!(delivery_note_id: @note.id).source_detached_at?
  end

  test "a V5 invoice and total credit export only with verified delivery and matching deadlines" do
    invoice = issue_credit_test_invoice
    credit = BillingWorkflow.credit!(**credit_arguments(invoice))
    delivery = invoice.snapshot.fetch("deliveries").sole
    refute_equal @note.reload.delivered_at.to_time, Time.iso8601(delivery.fetch("delivered_at"))
    previous = ENV[SellerBillingSyntheticExport::FLAG]
    ENV[SellerBillingSyntheticExport::FLAG] = "1"
    before = credit_test_state
    payload = nil
    SellerBillingSyntheticExport.generate!(shop: @shop, actor: @seller,
      from: invoice.issued_on.iso8601, to: invoice.issued_on.iso8601) { |bytes| payload = JSON.parse(bytes) }
    assert_equal true, payload.fetch("test_only")
    assert_equal true, payload.fetch("not_accounting_format")
    assert_equal [ invoice.id, credit.id ], payload.fetch("documents").pluck("id")
    assert_equal before, credit_test_state

    sample = invoice.dup
    sample.legal_snapshot = invoice.legal_snapshot.deep_dup
    sample.legal_snapshot.fetch("payment").fetch("fresh_produce").fetch("deadlines").sole["legal_due_on"] = "2099-01-01"
    ApplicationRecord.transaction do
      assert_raises(SellerBillingSyntheticExport::Invalid) do
        SellerBillingSyntheticExport.send(:verify_v5_deliveries!, sample, [ @note ], invoice.snapshot.fetch("deliveries"))
      end
    end
  ensure
    previous.nil? ? ENV.delete(SellerBillingSyntheticExport::FLAG) : ENV[SellerBillingSyntheticExport::FLAG] = previous
  end

  test "a contested V5 proof and an unauthorized actor cannot export a document" do
    invoice = issue_credit_test_invoice
    previous = ENV[SellerBillingSyntheticExport::FLAG]
    ENV[SellerBillingSyntheticExport::FLAG] = "1"
    yielded = false
    assert_raises(Pundit::NotAuthorizedError) do
      SellerBillingSyntheticExport.generate!(shop: @shop, actor: @buyer,
        from: invoice.issued_on.iso8601, to: invoice.issued_on.iso8601) { yielded = true }
    end
    refute yielded

    BillingB2bDeliveryProofWorkflow.contest!(note: @note, reason: "return", request_key: SecureRandom.uuid)
    before = credit_test_state
    assert_raises(SellerBillingSyntheticExport::Invalid) do
      SellerBillingSyntheticExport.generate!(shop: @shop, actor: @seller,
        from: invoice.issued_on.iso8601, to: invoice.issued_on.iso8601) { yielded = true }
    end
    refute yielded
    assert_equal before, credit_test_state
  ensure
    previous.nil? ? ENV.delete(SellerBillingSyntheticExport::FLAG) : ENV[SellerBillingSyntheticExport::FLAG] = previous
  end

  test "a V5 export serializes a concurrent delivery proof contest" do
    invoice = issue_credit_test_invoice
    previous = ENV[SellerBillingSyntheticExport::FLAG]
    ENV[SellerBillingSyntheticExport::FLAG] = "1"
    checked = Queue.new
    release = Queue.new
    contender = Queue.new
    exported = Queue.new
    contested = Queue.new
    workers = []
    workers << Thread.new do
      ApplicationRecord.connection_pool.with_connection do |connection|
        ActsAsTenant.with_tenant(@shop) do
          Current.set(session: @seller_session) do
            trace = TracePoint.new(:return) do |event|
              next unless event.self.equal?(BillingWorkflow) && event.method_id == :verify_delivery_proofs!

              trace.disable
              checked << connection.select_value("SELECT pg_backend_pid()").to_i
              Timeout.timeout(10) { release.pop }
            end
            trace.enable do
              SellerBillingSyntheticExport.generate!(shop: @shop, actor: @seller,
                from: invoice.issued_on.iso8601, to: invoice.issued_on.iso8601) { |bytes| exported << JSON.parse(bytes) }
            end
          end
        end
      end
    rescue StandardError => error
      exported << error
    end
    owner_pid = Timeout.timeout(10) { checked.pop }
    workers << Thread.new do
      ApplicationRecord.connection_pool.with_connection do |connection|
        ActsAsTenant.with_tenant(@shop) do
          Current.set(session: @seller_session) do
            contender << connection.select_value("SELECT pg_backend_pid()").to_i
            BillingB2bDeliveryProofWorkflow.contest!(note: @note, reason: "return", request_key: SecureRandom.uuid)
            contested << true
          end
        end
      end
    rescue StandardError => error
      contested << error
    end
    contender_pid = Timeout.timeout(10) { contender.pop }
    Timeout.timeout(10) do
      until ApplicationRecord.connection.select_value(
        "SELECT #{owner_pid} = ANY(pg_blocking_pids(#{contender_pid}))"
      )
        sleep 0.05
      end
    end
    assert_raises(ThreadError) { contested.pop(true) }
    release << true
    payload = Timeout.timeout(10) { exported.pop }
    raise payload if payload.is_a?(Exception)
    assert_equal [ invoice.id ], payload.fetch("documents").pluck("id")
    outcome = Timeout.timeout(10) { contested.pop }
    raise outcome if outcome.is_a?(Exception)
    assert_equal true, outcome
    assert_raises(SellerBillingSyntheticExport::Invalid) do
      SellerBillingSyntheticExport.generate!(shop: @shop, actor: @seller,
        from: invoice.issued_on.iso8601, to: invoice.issued_on.iso8601) { flunk "Contested proof must not export" }
    end
  ensure
    release << true if release
    workers&.each { |thread| thread.join(12) }
    previous.nil? ? ENV.delete(SellerBillingSyntheticExport::FLAG) : ENV[SellerBillingSyntheticExport::FLAG] = previous
  end

  test "a V5 export refuses retained sources without a customer or an intact draft version" do
    invoice = issue_credit_test_invoice
    sample = invoice.dup
    draft = invoice.invoice_draft
    version = invoice.invoice_draft_version
    draft.professional_customer_id = nil
    sample.association(:invoice_draft).target = draft
    assert_equal "Préparation indisponible",
      assert_raises(SellerBillingSyntheticExport::Invalid) {
        SellerBillingSyntheticExport.send(:verify_invoice_sources!, sample)
      }.message

    draft.professional_customer_id = @customer.id
    version.redacted_at = Time.current
    sample.association(:invoice_draft_version).target = version
    assert_equal "Préparation indisponible",
      assert_raises(SellerBillingSyntheticExport::Invalid) {
        SellerBillingSyntheticExport.send(:verify_invoice_sources!, sample)
      }.message
  end

  test "credit export keeps V4 compatibility and rejects incompatible versions" do
    invoice = issue_credit_test_invoice
    credit = BillingWorkflow.credit!(**credit_arguments(invoice))
    legacy_invoice = invoice.dup
    legacy_invoice.legal_snapshot = invoice.legal_snapshot.deep_dup.merge("version" => 4)
    legacy_credit = credit.dup
    legacy_credit.legal_snapshot = credit.legal_snapshot.deep_dup.merge("version" => 4)
    ApplicationRecord.transaction do
      @shop.lock!
      assert_equal 4, SellerBillingSyntheticExport.send(:verify_credit_identity!, legacy_credit, legacy_invoice).fetch("version")
      assert_raises(SellerBillingSyntheticExport::Invalid) do
        SellerBillingSyntheticExport.send(:verify_credit_identity!, credit, legacy_invoice)
      end
      assert_raises(SellerBillingSyntheticExport::Invalid) do
        SellerBillingSyntheticExport.send(:verify_credit_identity!, legacy_credit, invoice)
      end
      legacy_invoice.legal_snapshot["version"] = 6
      assert_raises(SellerBillingSyntheticExport::Invalid) do
        SellerBillingSyntheticExport.send(:document_data!, legacy_invoice)
      end
    end
  end

  test "a V5 email remains a locally intercepted simulation with two consent evaluations" do
    invoice = issue_credit_test_invoice
    file = BillingDocumentFile.find_by!(billing_document_id: invoice.id, kind: "synthetic_original_pdf")
    eligibility = { issuer_category: "sme", issuer_established: true, recipient_kind: "professional",
      recipient_established: true, recipient_taxable: true, operation: "domestic_goods", consent: true,
      evidence: "Synthetic evidence", review_on: "2027-06-01" }
    request = BillingEmailLab.register_original!(actor: @seller, document_id: invoice.id, file_id: file.id,
      contact_id: @contact.id, request_key: SecureRandom.uuid, eligibility:, recipient_confirmed: true)
    job = enqueue_email_for_test(request)
    calls = []
    trace = TracePoint.new(:call) do |event|
      calls << event.self if event.method_id == :perform! && event.self.equal?(BillingLocalSimulationTransport)
      flunk "Real transport must not be called" if event.self.equal?(BillingResendTransport) && event.method_id == :deliver!
    end
    deliveries_before = ActionMailer::Base.deliveries.dup
    trace.enable { job.perform_now }
    assert_equal [ BillingLocalSimulationTransport ], calls
    assert_equal deliveries_before, ActionMailer::Base.deliveries
    assert_equal "simulated_accepted", request.reload.status
    assert_nil request.resend_email_id
    evaluations = BillingEmailChannelEvaluation.where(billing_email_delivery_id: request.id).order(:stage).to_a
    assert_equal %w[pre_transport request], evaluations.map(&:stage)
    assert evaluations.all? { |evaluation| evaluation.decision == "allowed" && evaluation.policy_version == "b2b_v5_email_v1" }
  end

  test "a V5 email checks the invoice and credit against their retained delivery proof" do
    invoice = issue_credit_test_invoice
    credit = BillingWorkflow.credit!(**credit_arguments(invoice))
    sample = invoice.dup
    sample.id = invoice.id
    sample.legal_snapshot = invoice.legal_snapshot.deep_dup
    sample.legal_snapshot.fetch("operation").fetch("deliveries").sole["delivered_at"] = "2000-01-01T00:00:00.000000Z"
    ApplicationRecord.transaction do
      @shop.lock!
      assert_nil BillingEmailChannelEligibility.send(:delivery_proof_failure, document: invoice)
      assert_nil BillingEmailChannelEligibility.send(:delivery_proof_failure, document: credit)
      assert_equal "source_mismatch", BillingEmailChannelEligibility.send(:delivery_proof_failure, document: sample)
    end
    BillingB2bDeliveryProofWorkflow.contest!(note: @note, reason: "return", request_key: SecureRandom.uuid)
    ApplicationRecord.transaction do
      @shop.lock!
      assert_equal "delivery_proof_unverified", BillingEmailChannelEligibility.send(:delivery_proof_failure, document: invoice)
    end
  end

  test "email V5 assessment preserves V4 compatibility and enforces consent" do
    invoice = issue_credit_test_invoice
    eligibility = { issuer_category: "sme", issuer_established: true, recipient_kind: "professional",
      recipient_established: true, recipient_taxable: true, operation: "domestic_goods", consent: true,
      evidence: "Synthetic evidence", review_on: "2027-06-01" }
    digest = Digest::SHA256.hexdigest(@contact.email_address)
    consent = Struct.new(:event_type, :validity_kind, :evidence_reference, :consent_text_version).new(
      "granted", "no_expiry", "TEST:synthetic-proof", "TEST:synthetic-v1")
    original = BillingEmailConsentEvent.method(:latest_for)
    BillingEmailConsentEvent.define_singleton_method(:latest_for) { |**| consent }
    ApplicationRecord.transaction do
      @shop.lock!
      assessment = BillingEmailChannelEligibility.assess!(document: invoice, contact: @contact,
        customer_id: @customer.id, recipient_digest: digest, eligibility:)
      assert_equal "allowed", assessment.decision
      assert_equal "b2b_v5_email_v1", assessment.policy_version

      legacy = invoice.dup
      legacy.legal_snapshot = invoice.legal_snapshot.deep_dup.merge("version" => 4)
      legacy.association(:invoice_draft).target = invoice.invoice_draft
      assessment = BillingEmailChannelEligibility.assess!(document: legacy, contact: @contact,
        customer_id: @customer.id, recipient_digest: digest, eligibility:)
      assert_equal "allowed", assessment.decision
      assert_equal "b2b_v4_email_v1", assessment.policy_version

      consent.event_type = "withdrawn"
      assessment = BillingEmailChannelEligibility.assess!(document: invoice, contact: @contact,
        customer_id: @customer.id, recipient_digest: digest, eligibility:)
      assert_equal "consent_withdrawn", assessment.reason_code
      assert_equal "blocked", assessment.decision
    end
  ensure
    BillingEmailConsentEvent.define_singleton_method(:latest_for, original) if original
  end

  test "a V5 email with a newly contested proof is blocked before local simulation" do
    invoice = issue_credit_test_invoice
    file = BillingDocumentFile.find_by!(billing_document_id: invoice.id, kind: "synthetic_original_pdf")
    eligibility = { issuer_category: "sme", issuer_established: true, recipient_kind: "professional",
      recipient_established: true, recipient_taxable: true, operation: "domestic_goods", consent: true,
      evidence: "Synthetic evidence", review_on: "2027-06-01" }
    request = BillingEmailLab.register_original!(actor: @seller, document_id: invoice.id, file_id: file.id,
      contact_id: @contact.id, request_key: SecureRandom.uuid, eligibility:, recipient_confirmed: true)
    job = enqueue_email_for_test(request)
    BillingB2bDeliveryProofWorkflow.contest!(note: @note, reason: "return", request_key: SecureRandom.uuid)
    trace = TracePoint.new(:call) do |event|
      flunk "Contested proof must not reach transport" if event.self.equal?(BillingLocalSimulationTransport) &&
        event.method_id == :perform!
    end
    trace.enable do
      assert_raises(BillingResendDeliveryJob::Blocked) do
        job.perform_now
      end
    end
    assert_equal "blocked", request.reload.status
    evaluation = BillingEmailChannelEvaluation.find_by!(billing_email_delivery_id: request.id, stage: "pre_transport")
    assert_equal "blocked", evaluation.decision
    assert_equal "delivery_proof_unverified", evaluation.reason_code
  end

  test "a session setting cannot bypass proof and document immutability" do
    proof = record_proof
    review = BillingB2bDeliveryProofWorkflow.read_for_review!(note: @note, request_key: SecureRandom.uuid)
    item = BillingB2bDeliveryProofItem.find_by!(proof_id: proof.id)
    attachment = ActiveStorage::Attachment.find_by!(record_type: "BillingB2bDeliveryProof", record_id: proof.id)

    [
      "UPDATE public.billing_b2b_delivery_proofs SET customer_name = 'changed' WHERE id = #{proof.id}",
      "DELETE FROM public.billing_b2b_delivery_proofs WHERE id = #{proof.id}",
      "UPDATE public.billing_b2b_delivery_proof_items SET quantity = quantity WHERE id = #{item.id}",
      "DELETE FROM public.billing_b2b_delivery_proof_items WHERE id = #{item.id}",
      "UPDATE public.billing_b2b_delivery_proof_events SET reason = reason WHERE id = #{review.view_event_id}",
      "DELETE FROM public.billing_b2b_delivery_proof_events WHERE id = #{review.view_event_id}",
      "UPDATE public.active_storage_attachments SET name = name WHERE id = #{attachment.id}",
      "DELETE FROM public.active_storage_attachments WHERE id = #{attachment.id}",
      "UPDATE public.active_storage_blobs SET filename = filename WHERE id = #{proof.blob_id}",
      "DELETE FROM public.active_storage_blobs WHERE id = #{proof.blob_id}"
    ].each do |statement|
      error = assert_raises(ActiveRecord::StatementInvalid) do
        ActiveRecord::Base.transaction(requires_new: true) do
          ActiveRecord::Base.connection.execute("SELECT set_config('billing_b2b.purge_authorized', 'true', true)")
          ActiveRecord::Base.connection.execute(statement)
        end
      end
      assert_equal "55000", error.cause.result.error_field(PG::Result::PG_DIAG_SQLSTATE)
    end
  end

  private
    def issue_credit_test_invoice
      record_proof
      review = BillingB2bDeliveryProofWorkflow.read_for_review!(note: @note, request_key: SecureRandom.uuid)
      BillingB2bDeliveryProofWorkflow.verify!(note: @note, view_event_id: review.view_event_id,
        request_key: SecureRandom.uuid)
      draft = prepare
      issue(draft, generate(draft))
    end

    def credit_arguments(invoice)
      lines = invoice.billing_invoice_lines.order(:id).map do |line|
        { original_line_id: line.id, quantity: line.quantity.to_s("F") }
      end
      fees = invoice.billing_invoice_fees.order(:id).map do |fee|
        { original_fee_id: fee.id, commercial_cents: fee.commercial_cents }
      end
      { actor: Current.user, invoice_id: invoice.id, lines:, fees:,
        expected: invoice.fiscal_snapshot.fetch("totals").slice("base_cents", "tax_cents", "total_cents").symbolize_keys,
        request_key: SecureRandom.uuid, identity_confirmation: synthetic_identity_confirmation(invoice),
        credit_intention: "original_invoice" }
    end

    def credit_test_state
      { number: @issuer.reload.next_number, documents: BillingDocument.count,
        lines: BillingCreditLine.count, fees: BillingCreditFee.count, files: BillingDocumentFile.count }
    end

    def record_proof
      items = @order.order_items.map { |item| { order_item_id: item.id, quantity: item.quantity } }
      BillingB2bDeliveryProofWorkflow.record!(note: @note, actual_at: @actual_at, items:, request_key: SecureRandom.uuid)
    end

    def prepare
      InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id, month: @month,
        note_ids: [ @note.id ], key: SecureRandom.uuid)
    end

    def generate(draft)
      InvoiceDraftWorkflow.generate!(actor: @seller, draft_id: draft.id, key: SecureRandom.uuid)
    end

    def issue(draft, version, key: SecureRandom.uuid)
      BillingWorkflow.issue!(actor: @seller, draft_id: draft.id, version_id: version.id,
        request_key: key, legal_details: @legal_details)
    end

    def fresh_produce_details
      {
        deliveries: [ {
          note_id: @note.id,
          location: { zone: "Europe/Paris", territory: "metropolitan_france", confirmed: true, reference: "Synthetic location" },
          eligibility: { confirmed: true, reference: "Synthetic fresh goods" },
          contract: { kind: "none", due_on: nil, confirmed: true, reference: "Synthetic contract" }
        } ],
        fiscal_year: { starts_on: "#{Time.current.in_time_zone('Paris').year}-01-01", confirmed: true,
          reference: "Synthetic fiscal year" },
        late_approval: nil
      }
    end

    def issuance_state
      {
        number: @issuer.reload.next_number,
        documents: BillingDocument.count,
        links: BillingDocumentDelivery.count,
        markers: BillingB2bSyntheticIssuance.count,
        files: BillingDocumentFile.count
      }
    end
end
