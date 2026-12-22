require_relative "billing_workflow_test"

class BillingPgFileLabFixtures < BillingWorkflowFixtures
  @billing_fixture_class = true

  self.use_transactional_tests = false

  def setup
    skip "Requires a disposable isolated test database" unless ENV["BILLING_ISOLATED_TEST"] == "1"

    super
  end

  def with_override(target, name, replacement)
    original = target.method(name)
    target.define_singleton_method(name, replacement)
    yield
  ensure
    target.define_singleton_method(name, original) if original
  end

  def issue_file(scenario = @scenario, key: SecureRandom.uuid, kind: "synthetic_payload", &producer)
    context(scenario) do
      BillingPgFileLab.persist!(kind:, producer:) do
        BillingWorkflow.send(:issue_document!, actor: scenario.fetch(:seller), draft_id: scenario.fetch(:draft).id,
          version_id: scenario.fetch(:version).id, request_key: key, legal_details: scenario.fetch(:legal_details))
      end
    end
  end

  def specimen(document)
    BillingDocumentPdf.render(document:).pdf
  end
end

class BillingPgFileLabTest < BillingPgFileLabFixtures
  test "pg file accepts exactly ten mebibytes and restores exact binary bytes" do
    bytes = "\x00\xFF".b * 5_242_880
    assert_equal 10_485_760, bytes.bytesize
    result = issue_file { bytes }
    assert_equal bytes, context { BillingPgFileLab.read!(document: result.document, kind: "synthetic_payload") }
    assert_equal 10_485_760, result.file.byte_size
    assert_equal Digest::SHA256.hexdigest(bytes), result.file.sha256
  end

  test "pg file explicitly rejects one byte over limit without a committed number" do
    before_number = issuer_number
    before_count = context { BillingDocument.count }
    bytes = "\x00".b * 10_485_761
    assert_equal 10_485_761, bytes.bytesize
    assert_raises(BillingPgFileLab::FileTooLarge) { issue_file { bytes } }
    assert_equal before_number, issuer_number
    assert_equal before_count, context { BillingDocument.count }
    assert_equal 0, context { BillingDocumentFile.count }
  end

  test "pg file rejects empty input and rolls back number" do
    before_number = issuer_number
    assert_raises(BillingPgFileLab::InvalidFile) { issue_file { "".b } }
    assert_equal before_number, issuer_number
    assert_equal 0, context { BillingDocumentFile.count }
  end

  test "pg file database rejects oversize and incorrect digest without relying on the service" do
    invoice = issue
    context do
      bytes = "\x00".b * 10_485_761
      attributes = { shop_id: invoice.shop_id, billing_document_id: invoice.id, kind: "synthetic_payload",
        media_type: "application/octet-stream", content: bytes, byte_size: bytes.bytesize,
        sha256: Digest::SHA256.hexdigest(bytes), created_at: Time.current }
      error = assert_raises(ActiveRecord::StatementInvalid) { BillingDocumentFile.create!(attributes) }
      assert_equal "billing_document_file_content", error.cause.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME)
      attributes.merge!(content: "synthetic", byte_size: 9, sha256: "0" * 64)
      error = assert_raises(ActiveRecord::StatementInvalid) { BillingDocumentFile.create!(attributes) }
      assert_equal "billing_document_file_content", error.cause.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME)
      assert_equal 0, BillingDocumentFile.where(kind: "synthetic_payload").count
    end
  end

  test "pg file stores a specimen and retry does not regenerate or change it" do
    key = SecureRandom.uuid
    result = issue_file(key:, kind: "specimen_pdf") { |document| specimen(document) }
    original = context { BillingPgFileLab.read!(document: result.document, kind: "specimen_pdf") }
    text = PDF::Reader.new(StringIO.new(original)).pages.map(&:text).join("\n")
    assert_includes text, "SPÉCIMEN — TEST — NON VALABLE"
    assert_includes text, result.document.number.to_s
    repeated = issue_file(key:, kind: "specimen_pdf") { raise "retry regenerated the document" }
    assert_equal result.document.id, repeated.document.id
    assert_equal result.file.id, repeated.file.id
    assert_equal original, context { BillingPgFileLab.read!(document: repeated.document, kind: "specimen_pdf") }
    assert_equal 1, context { BillingDocumentFile.count }
  end

  test "pg file rejects previously issued document with no file without rewriting it" do
    key = SecureRandom.uuid
    invoice = context do
      BillingWorkflow.send(:issue_document!, actor: @scenario.fetch(:seller), draft_id: @scenario.fetch(:draft).id,
        version_id: @scenario.fetch(:version).id, request_key: key, legal_details: @scenario.fetch(:legal_details))
    end
    before = context do
      BillingDocument.where(id: invoice.id).pick(Arel.sql("xmin::text"), Arel.sql("md5(to_jsonb(billing_documents)::text)"))
    end
    assert_raises(BillingPgFileLab::MissingFile) { issue_file(key:) { raise "historical document was regenerated" } }
    after = context do
      BillingDocument.where(id: invoice.id).pick(Arel.sql("xmin::text"), Arel.sql("md5(to_jsonb(billing_documents)::text)"))
    end
    assert_equal before, after
    assert_equal 0, context { BillingDocumentFile.where(billing_document: invoice).count }
  end

  test "pg file rolls back document number and bytes on file creation failure" do
    number = issuer_number
    count = context { BillingDocument.count }
    key = SecureRandom.uuid
    create = BillingDocumentFile.method(:create!)
    failure = ->(**args) { create.call(**args); raise IOError, "synthetic insertion failure" }
    with_override(BillingDocumentFile, :create!, failure) do
      assert_raises(IOError) { issue_file(key:) { "synthetic" } }
    end
    assert_equal number, issuer_number
    assert_equal count, context { BillingDocument.count }
    assert_equal 0, context { BillingDocumentFile.count }
    result = issue_file(key:) { "synthetic" }
    assert_equal number, result.document.number
  end

  test "pg file retry after lost commit acknowledgement returns original bytes" do
    key = SecureRandom.uuid
    transaction = BillingDocument.method(:transaction)
    failure = lambda do |*args, **options, &block|
      transaction.call(*args, **options, &block)
      raise IOError, "synthetic lost commit acknowledgement"
    end
    before_number = issuer_number
    with_override(BillingDocument, :transaction, failure) do
      assert_raises(IOError) { issue_file(key:) { "synthetic" } }
    end
    assert_equal before_number + 1, issuer_number
    result = issue_file(key:) { raise "retry regenerated bytes" }
    assert_equal "synthetic", context { BillingPgFileLab.read!(document: result.document, kind: "synthetic_payload") }
    assert_equal 1, context { BillingDocumentFile.count }
  end

  test "pg file database protects bytes from SQL changes and cross tenant association" do
    first = @scenario
    result = issue_file(first) { "synthetic" }
    context(first) do
      assert_raises(ActiveRecord::StatementInvalid) { result.file.update_columns(content: "changed") }
      assert_raises(ActiveRecord::StatementInvalid) { result.file.delete }
      assert_equal "synthetic", BillingPgFileLab.read!(document: result.document, kind: "synthetic_payload")
    end
    other = build_scenario(two_notes: false)
    context(other) do
      bytes = "other"
      assert_raises(ActiveRecord::InvalidForeignKey) do
        BillingDocumentFile.insert_all!([ { shop_id: other.fetch(:shop).id, billing_document_id: result.document.id,
          kind: "specimen_pdf", media_type: "application/pdf", content: bytes, byte_size: bytes.bytesize,
          sha256: Digest::SHA256.hexdigest(bytes), created_at: Time.current } ])
      end
      assert_raises(ActiveRecord::RecordNotFound) do
        BillingPgFileLab.read!(document: result.document, kind: "synthetic_payload")
      end
    end
  end

  test "pg file respects buyer rights after anonymization for invoice and credit" do
    invoice_result = issue_file(kind: "specimen_pdf") { |document| specimen(document) }
    invoice = invoice_result.document
    line = context { invoice.billing_invoice_lines.first }
    credit_result = context do
      BillingPgFileLab.persist!(kind: "specimen_pdf", producer: ->(document) { specimen(document) }) do
        BillingWorkflow.send(:credit_document!, actor: @seller, invoice_id: invoice.id,
          lines: [ { original_line_id: line.id, quantity: "1" } ], expected: { base_cents: 100, tax_cents: 20, total_cents: 120 },
          request_key: SecureRandom.uuid, identity_confirmation: @scenario.fetch(:legal_details).slice(:issuer, :customer),
          credit_intention: "original_invoice")
      end
    end
    context do
      @scenario.fetch(:notes).each do |note|
        DeliveryNoteBuyerAttribution.create!(shop: @shop, delivery_note: note, user: @buyer)
      end
      Order.where(id: @scenario.fetch(:notes).map(&:order_id)).update_all(
        user_id: nil, fulfillment_slot_id: nil, submission_key: nil, summary_digest: nil, anonymized_at: Time.current
      )
      access = @customer.professional_customer_accesses.find_by!(user: @buyer)
      access.update!(can_view_invoice_drafts: true, can_view_deliveries: true)
      Current.session = @buyer_session
      [ invoice, credit_result.document ].each do |document|
        assert_includes BillingPgFileLab.read!(document:, kind: "specimen_pdf"), "%PDF"
      end
      access.update!(revoked_at: Time.current)
      [ invoice, credit_result.document ].each do |document|
        assert_raises(ActiveRecord::RecordNotFound) { BillingPgFileLab.read!(document:, kind: "specimen_pdf") }
      end
    end
  end

  test "pg file reads only the credit synthetic original under current tenant and buyer rights" do
    invoice = issue
    line = context { invoice.billing_invoice_lines.first! }
    credit_document = credit(invoice:, lines: [ { original_line_id: line.id, quantity: "1" } ],
      expected: { base_cents: 100, tax_cents: 20, total_cents: 120 })
    invoice_bytes, credit_bytes = context do
      [ invoice, credit_document ].map { |document| BillingPgFileLab.read!(document:, kind: "synthetic_original_pdf") }
    end
    assert_not_equal invoice_bytes, credit_bytes
    text = PDF::Reader.new(StringIO.new(credit_bytes)).pages.map(&:text).join("\n")
    assert_includes text, "ORIGINAL SYNTHÉTIQUE"
    assert_includes text, credit_document.number.to_s
    assert_not BillingDocumentPolicy.new(@seller, credit_document).email?

    context do
      credit_file = BillingDocumentFile.find_by!(billing_document: credit_document, kind: "synthetic_original_pdf")
      credit_file.content = "corrupted synthetic data"
      assert_raises(BillingPgFileLab::IntegrityError) { credit_file.verified_bytes! }
      invoice_file = BillingDocumentFile.find_by!(billing_document: invoice, kind: "synthetic_original_pdf")
      assert_raises(ActiveRecord::InvalidForeignKey) do
        BillingEmailDelivery.insert_all!([ { shop_id: @shop.id, billing_document_id: credit_document.id,
          billing_document_file_id: invoice_file.id, professional_customer_id: @customer.id,
          professional_contact_id: @contact.id, actor_id: @seller.id, request_key: SecureRandom.uuid,
          recipient_digest: "0" * 64, eligibility: {}, status: "pending", created_at: Time.current, updated_at: Time.current } ])
      end
      @scenario.fetch(:notes).each do |note|
        DeliveryNoteBuyerAttribution.create!(shop: @shop, delivery_note: note, user: @buyer)
      end
      Order.where(id: @scenario.fetch(:notes).map(&:order_id)).update_all(
        user_id: nil, fulfillment_slot_id: nil, submission_key: nil, summary_digest: nil, anonymized_at: Time.current
      )
      access = @customer.professional_customer_accesses.find_by!(user: @buyer)
      access.update!(can_view_invoice_drafts: true, can_view_deliveries: true)
      Current.session = @buyer_session
      assert_equal credit_bytes, BillingPgFileLab.read!(document: credit_document, kind: "synthetic_original_pdf")
      access.update!(revoked_at: Time.current)
      assert_raises(ActiveRecord::RecordNotFound) do
        BillingPgFileLab.read!(document: credit_document, kind: "synthetic_original_pdf")
      end
    end
    other = build_scenario(two_notes: false)
    context(other) do
      assert_raises(ActiveRecord::RecordNotFound) do
        BillingPgFileLab.read!(document: credit_document, kind: "synthetic_original_pdf")
      end
    end
  end

  test "pg file remains closed and refuses ambient transactions" do
    Rails.configuration.x.billing_enabled = false
    assert_raises(BillingPgFileLab::Unavailable) { issue_file { "synthetic" } }
    Rails.configuration.x.billing_enabled = true
    assert_raises(BillingPgFileLab::AmbientTransaction) do
      BillingDocument.transaction { issue_file { "synthetic" } }
    end
  end
end
