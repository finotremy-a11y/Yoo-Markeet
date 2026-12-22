require_relative "billing_documents_controller_test"
require "pdf/reader"

class Seller::BillingArchiveExercise < Seller::BillingDocumentsControllerTest
  self.use_transactional_tests = false

  def before_setup
    skip "Requires a disposable isolated test database" unless ENV["BILLING_ISOLATED_TEST"] == "1"

    super
  end

  setup do
    Rails.configuration.x.billing_enabled = true
    @draft, @version, @note, @issuer = ActsAsTenant.with_tenant(@shop) do
      @product.update!(tax_rate_percent: 20, tax_treatment: "taxable")
      @product.price_rules.find_by!(customer_type: "professional").update!(superseded_at: Time.current)
      @product.price_rules.create!(shop: @shop, created_by: @seller, customer_type: "professional",
        price_cents: 120, price_basis: "ttc", gross_unit_ht_cents: 100)
      @slot.fulfillment_point.update!(fee_cents: 0)
      order = submit_professional_order
      deliver_professional_order(order)
      note = order.reload.delivery_note
      Current.session = @seller_session
      draft = InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id,
        month: note.delivered_at.in_time_zone("Paris").strftime("%Y-%m"), note_ids: [ note.id ], key: SecureRandom.uuid)
      version = InvoiceDraftWorkflow.generate!(actor: @seller, draft_id: draft.id, key: SecureRandom.uuid)
      issuer = BillingIssuer.create!(shop: @shop, legal_reference: SecureRandom.uuid, legal_identity: { "name" => "Synthetic issuer" })
      BillingIssuerShop.create!(shop: @shop, billing_issuer: issuer)
      [ draft, version, note, issuer ]
    end
    @details = synthetic_billing_details(customer: @customer, notes: [ @note ])
    @invoice_key = SecureRandom.uuid
    sign_in_as(@seller)
  end

  def with_override(target, name, replacement)
    original = target.method(name)
    target.define_singleton_method(name, replacement)
    yield
  ensure
    target.define_singleton_method(name, original) if original
  end

  def invoice_input(key = @invoice_key)
    { version_id: @version.id, request_key: key, legal_details: @details }
  end

  def post_invoice(input)
    post seller_invoice_draft_billing_invoices_path(@draft), params: { billing_invoice: input }, as: :json
  end

  def prepare_credit
    post_invoice(invoice_input)
    assert_response :success
    @invoice = ActsAsTenant.with_tenant(@shop) { BillingDocument.find(response.parsed_body.fetch("id")) }
    @line = ActsAsTenant.with_tenant(@shop) { @invoice.billing_invoice_lines.first! }
    @credit_key = SecureRandom.uuid
  end

  def credit_input
    { request_key: @credit_key, lines: [ { original_line_id: @line.id, quantity: "1" } ],
      expected: { base_cents: 100, tax_cents: 20, total_cents: 120 },
      identity_confirmation: synthetic_identity_confirmation(@invoice), credit_intention: "original_invoice" }
  end

  def post_credit(input)
    post seller_billing_invoice_credits_path(@invoice), params: { billing_credit: input }, as: :json
  end

  def post_kind(kind, input)
    kind == :invoice ? post_invoice(input) : post_credit(input)
  end

  def state
    ActsAsTenant.with_tenant(@shop) do
      [ BillingDocument.count, BillingDocumentFile.count, @issuer.reload.next_number ]
    end
  end

  def assert_archived_original(id, kind)
    file_kind = kind == :invoice ? "definitive_original_pdf" : "synthetic_original_pdf"
    marker = kind == :invoice ? "ÉPREUVE DE RENDU — TEST — NON VALABLE" : "ORIGINAL SYNTHÉTIQUE — TEST — NON VALABLE"
    file = ActsAsTenant.with_tenant(@shop) { BillingDocumentFile.find_by!(billing_document_id: id, kind: file_kind) }
    text = PDF::Reader.new(StringIO.new(file.content)).pages.map(&:text).join("\n")
    assert_includes text, marker
    [ file.id, file.content, file.sha256 ]
  end

  [ :invoice, :credit ].each do |kind|
    [ :generation, :insertion ].each do |failure|
      test "archival #{kind} #{failure} failure rolls back and same request succeeds" do
        prepare_credit if kind == :credit
        input = kind == :invoice ? invoice_input : credit_input
        before = state
        if failure == :generation
          renderer = kind == :invoice ? :render_test_definitive_candidate : :render_synthetic_original
          with_override(BillingDocumentPdf, renderer, ->(**) { raise BillingDocumentPdf::MissingData.new([ :synthetic ]) }) do
            post_kind(kind, input)
          end
        else
          create = BillingDocumentFile.method(:create!)
          with_override(BillingDocumentFile, :create!, ->(**args) {
            create.call(**args)
            BillingDocumentFile.lease_connection.execute("SELECT 1 / 0")
          }) do
            post_kind(kind, input)
          end
        end
        assert_response :service_unavailable
        assert_equal I18n.t("invoicing.billing_storage_unavailable"), response.body
        assert_equal before, state
        post_kind(kind, input)
        assert_response :success
        assert_equal before.zip([ 1, 1, 1 ]).map(&:sum), state
        assert_archived_original(response.parsed_body.fetch("id"), kind)
      end
    end

    test "archival #{kind} retries a lost commit acknowledgement without regeneration" do
      prepare_credit if kind == :credit
      input = kind == :invoice ? invoice_input : credit_input
      before = state
      transaction = BillingDocument.method(:transaction)
      lost_ack = lambda do |*args, **options, &block|
        transaction.call(*args, **options, &block)
        raise ActiveRecord::ConnectionNotEstablished, "synthetic lost acknowledgement"
      end
      with_override(BillingDocument, :transaction, lost_ack) { post_kind(kind, input) }
      assert_response :service_unavailable
      assert_equal I18n.t("invoicing.billing_storage_unavailable"), response.body
      assert_equal before.zip([ 1, 1, 1 ]).map(&:sum), state
      document = ActsAsTenant.with_tenant(@shop) { BillingDocument.find_by!(request_key: input.fetch(:request_key)) }
      original = assert_archived_original(document.id, kind)
      renderer = kind == :invoice ? :render_test_definitive_candidate : :render_synthetic_original
      with_override(BillingDocumentPdf, renderer, ->(**) { raise "retry regenerated the original" }) do
        post_kind(kind, input)
      end
      assert_response :success
      assert_equal document.id, response.parsed_body.fetch("id")
      assert_equal original, assert_archived_original(document.id, kind)
      assert_equal before.zip([ 1, 1, 1 ]).map(&:sum), state
      changed = input.deep_dup
      if kind == :invoice
        changed[:legal_details][:payment][:late_penalty][:validation_reference] = "Changed synthetic terms"
      else
        changed[:lines][0][:quantity] = "2"
        changed[:expected] = { base_cents: 200, tax_cents: 40, total_cents: 240 }
      end
      post_kind(kind, changed)
      assert_response :unprocessable_entity
      assert_equal original, assert_archived_original(document.id, kind)
      assert_equal before.zip([ 1, 1, 1 ]).map(&:sum), state
    end

    test "archival #{kind} refuses an existing document without a file" do
      prepare_credit if kind == :credit
      input = kind == :invoice ? invoice_input : credit_input
      Current.session = @seller_session
      document = ActsAsTenant.with_tenant(@shop) do
        if kind == :invoice
          BillingWorkflow.send(:issue_document!, actor: @seller, draft_id: @draft.id, version_id: @version.id,
            request_key: input.fetch(:request_key), legal_details: @details)
        else
          BillingWorkflow.send(:credit_document!, actor: @seller, invoice_id: @invoice.id, lines: input.fetch(:lines),
            expected: input.fetch(:expected), request_key: input.fetch(:request_key),
            identity_confirmation: input.fetch(:identity_confirmation), credit_intention: input.fetch(:credit_intention))
        end
      end
      before = state
      fingerprint = ActsAsTenant.with_tenant(@shop) do
        BillingDocument.where(id: document.id).pick(Arel.sql("xmin::text"), Arel.sql("md5(to_jsonb(billing_documents)::text)"))
      end
      post_kind(kind, input)
        assert_response :service_unavailable
      assert_equal before, state
      assert_equal fingerprint, ActsAsTenant.with_tenant(@shop) {
        BillingDocument.where(id: document.id).pick(Arel.sql("xmin::text"), Arel.sql("md5(to_jsonb(billing_documents)::text)"))
      }
    end
  end

  test "archival requires the isolated laboratory guard" do
    prepare_credit
    original = ENV.delete("BILLING_ISOLATED_TEST")
    before = state
    post_invoice(invoice_input)
    assert_response :not_found
    assert_equal before, state
    post_credit(credit_input)
    assert_response :service_unavailable
    assert_equal before, state
  ensure
    ENV["BILLING_ISOLATED_TEST"] = original if original
  end
end
