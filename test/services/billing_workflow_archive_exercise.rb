require_relative "billing_workflow_test"
require "pdf/reader"

class BillingWorkflowArchiveExercise < BillingWorkflowFixtures
  def with_override(target, name, replacement)
    original = target.method(name)
    target.define_singleton_method(name, replacement)
    yield
  ensure
    target.define_singleton_method(name, original) if original
  end

  def arguments_for(kind)
    if kind == :issue!
      { actor: @scenario.fetch(:seller), draft_id: @scenario.fetch(:draft).id, version_id: @scenario.fetch(:version).id,
        request_key: SecureRandom.uuid, legal_details: @scenario.fetch(:legal_details) }
    else
      invoice = issue
      line = context { invoice.billing_invoice_lines.first! }
      { actor: @scenario.fetch(:seller), invoice_id: invoice.id, lines: [ { original_line_id: line.id, quantity: "1" } ],
        expected: { base_cents: 100, tax_cents: 20, total_cents: 120 }, request_key: SecureRandom.uuid,
        identity_confirmation: @scenario.fetch(:legal_details).slice(:issuer, :customer), credit_intention: "original_invoice" }
    end
  end

  def call_workflow(kind, args)
    context { BillingWorkflow.public_send(kind, **args) }
  end

  def state
    context { [ BillingDocument.count, BillingDocumentFile.count, @issuer.reload.next_number ] }
  end

  def file_for(document)
    context { BillingDocumentFile.find_by!(billing_document: document, kind: "synthetic_original_pdf") }
  end

  [ :issue!, :credit! ].each do |kind|
    [ :generation, :insertion ].each do |failure|
      test "direct archival #{kind} #{failure} failure rolls back before retry" do
        args = arguments_for(kind)
        before = state
        if failure == :generation
          with_override(BillingDocumentPdf, :render_synthetic_original, ->(**) { raise BillingDocumentPdf::MissingData.new([ :synthetic ]) }) do
            assert_raises(BillingDocumentPdf::MissingData) { call_workflow(kind, args) }
          end
        else
          create = BillingDocumentFile.method(:create!)
          with_override(BillingDocumentFile, :create!, ->(**attributes) {
            create.call(**attributes)
            BillingDocumentFile.lease_connection.execute("SELECT 1 / 0")
          }) do
            assert_raises(ActiveRecord::StatementInvalid) { call_workflow(kind, args) }
          end
        end
        assert_equal before, state
        document = call_workflow(kind, args)
        assert_equal before.zip([ 1, 1, 1 ]).map(&:sum), state
        assert_equal "synthetic_original_pdf", file_for(document).kind
        assert_empty context { BillingDocumentFile.where(billing_document: document, kind: "definitive_original_pdf") }
        reader = PDF::Reader.new(StringIO.new(file_for(document).content))
        reader.pages.each do |page|
          assert_includes page.text, "ORIGINAL SYNTHÉTIQUE — TEST — NON VALABLE"
          assert_not_includes page.text, "SPÉCIMEN"
        end
      end
    end

    test "direct archival #{kind} retries a lost commit acknowledgement without regeneration" do
      args = arguments_for(kind)
      before = state
      transaction = BillingDocument.method(:transaction)
      lost_ack = lambda do |*values, **options, &block|
        transaction.call(*values, **options, &block)
        raise ActiveRecord::ConnectionNotEstablished, "synthetic lost acknowledgement"
      end
      with_override(BillingDocument, :transaction, lost_ack) do
        assert_raises(ActiveRecord::ConnectionNotEstablished) { call_workflow(kind, args) }
      end
      assert_equal before.zip([ 1, 1, 1 ]).map(&:sum), state
      document = context { BillingDocument.find_by!(request_key: args.fetch(:request_key)) }
      original = file_for(document)
      bytes = original.content
      retried = with_override(BillingDocumentPdf, :render_synthetic_original, ->(**) { raise "retry regenerated the original" }) do
        call_workflow(kind, args)
      end
      assert_equal document.id, retried.id
      assert_equal original.id, file_for(retried).id
      assert_equal bytes, file_for(retried).content
      assert_equal bytes, context { BillingPgFileLab.read!(document: retried, kind: "synthetic_original_pdf") }
      assert_equal before.zip([ 1, 1, 1 ]).map(&:sum), state
      changed = args.dup
      if kind == :issue!
        changed[:legal_details] = args.fetch(:legal_details).deep_dup
        changed[:legal_details][:payment][:late_penalty][:validation_reference] = "Changed synthetic terms"
      else
        changed[:lines] = args.fetch(:lines).deep_dup
        changed[:lines][0][:quantity] = "2"
        changed[:expected] = { base_cents: 200, tax_cents: 40, total_cents: 240 }
      end
      assert_raises(BillingWorkflow::Invalid) { call_workflow(kind, changed) }
      assert_equal bytes, file_for(retried).content
      assert_equal before.zip([ 1, 1, 1 ]).map(&:sum), state
    end

    test "direct archival #{kind} refuses an existing document without a file" do
      args = arguments_for(kind)
      private_method = kind == :issue! ? :issue_document! : :credit_document!
      document = context { BillingWorkflow.send(private_method, **args) }
      before = state
      fingerprint = context do
        BillingDocument.where(id: document.id).pick(Arel.sql("xmin::text"), Arel.sql("md5(to_jsonb(billing_documents)::text)"))
      end
      assert_raises(BillingPgFileLab::MissingFile) { call_workflow(kind, args) }
      assert_equal before, state
      assert_equal fingerprint, context {
        BillingDocument.where(id: document.id).pick(Arel.sql("xmin::text"), Arel.sql("md5(to_jsonb(billing_documents)::text)"))
      }
    end

    test "direct archival #{kind} refuses to substitute a historical specimen for an original" do
      args = arguments_for(kind)
      private_method = kind == :issue! ? :issue_document! : :credit_document!
      document = context { BillingWorkflow.send(private_method, **args) }
      specimen = context do
        bytes = BillingDocumentPdf.render(document:).pdf
        BillingDocumentFile.create!(shop: @scenario.fetch(:shop), billing_document: document,
          kind: "specimen_pdf", media_type: "application/pdf", content: bytes,
          byte_size: bytes.bytesize, sha256: Digest::SHA256.hexdigest(bytes))
      end
      before = state
      fingerprint = context do
        BillingDocument.where(id: document.id).pick(Arel.sql("xmin::text"), Arel.sql("md5(to_jsonb(billing_documents)::text)"))
      end
      with_override(BillingDocumentPdf, :render_synthetic_original, ->(**) { raise "historical document was promoted" }) do
        assert_raises(BillingPgFileLab::MissingFile) { call_workflow(kind, args) }
      end
      assert_equal before, state
      assert_equal fingerprint, context {
        BillingDocument.where(id: document.id).pick(Arel.sql("xmin::text"), Arel.sql("md5(to_jsonb(billing_documents)::text)"))
      }
      assert_equal [ "specimen_pdf", specimen.content ], context { specimen.reload.attributes.values_at("kind", "content") }
      assert_empty context { BillingDocumentFile.where(billing_document: document, kind: "synthetic_original_pdf") }
    end

    test "direct archival #{kind} refuses an ambient transaction" do
      args = arguments_for(kind)
      before = state
      BillingDocument.transaction do
        assert_raises(BillingPgFileLab::AmbientTransaction) { call_workflow(kind, args) }
      end
      assert_equal before, state
    end
  end

  test "original pdf SQL constraint enforces media integrity and uniqueness" do
    document = call_workflow(:issue!, arguments_for(:issue!))
    file = file_for(document)
    attributes = { shop_id: document.shop_id, billing_document_id: document.id, kind: "synthetic_original_pdf",
      media_type: "application/octet-stream", content: file.content, byte_size: file.byte_size,
      sha256: file.sha256, created_at: Time.current }
    context do
      error = assert_raises(ActiveRecord::StatementInvalid) { BillingDocumentFile.insert_all!([ attributes ]) }
      assert_equal "billing_document_file_content", error.cause.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME)
      attributes[:media_type] = "application/pdf"
      attributes[:sha256] = "0" * 64
      error = assert_raises(ActiveRecord::StatementInvalid) { BillingDocumentFile.insert_all!([ attributes ]) }
      assert_equal "billing_document_file_content", error.cause.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME)
      attributes[:sha256] = file.sha256
      assert_raises(ActiveRecord::RecordNotUnique) { BillingDocumentFile.insert_all!([ attributes ]) }
      assert_equal file.content, file.reload.verified_bytes!
    end
  end

  test "generic file lab cannot label caller supplied bytes as any original" do
    args = arguments_for(:issue!)
    before = state
    %w[original_pdf synthetic_original_pdf definitive_original_pdf].each do |kind|
      assert_raises(ArgumentError) do
        context do
          BillingPgFileLab.persist!(kind:, producer: ->(document) { BillingDocumentPdf.render(document:).pdf }) do
            BillingWorkflow.send(:issue_document!, **args)
          end
        end
      end
    end
    assert_equal before, state
  end

  test "database prevents two original classifications for the same document" do
    document = call_workflow(:issue!, arguments_for(:issue!))
    file = file_for(document)
    attributes = { shop_id: document.shop_id, billing_document_id: document.id, kind: "definitive_original_pdf",
      media_type: "application/pdf", content: file.content, byte_size: file.byte_size,
      sha256: file.sha256, created_at: Time.current }

    context do
      error = assert_raises(ActiveRecord::RecordNotUnique) { BillingDocumentFile.insert_all!([ attributes ]) }
      assert_equal "index_billing_document_single_original_file",
        error.cause.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME)
      assert_equal [ "synthetic_original_pdf" ], BillingDocumentFile.where(billing_document: document).pluck(:kind)
    end
  end

  [ :issue!, :credit! ].each do |kind|
    test "direct archival #{kind} refuses an invalid archived original without regeneration" do
      args = arguments_for(kind)
      document = call_workflow(kind, args)
      file = file_for(document)
      before = state
      find_file = BillingDocumentFile.method(:find_by)
      invalid_file = lambda do |*arguments, **options|
        found = find_file.call(*arguments, **options)
        found.define_singleton_method(:verified_bytes!) { raise BillingPgFileLab::IntegrityError } if found
        found
      end
      with_override(BillingDocumentFile, :find_by, invalid_file) do
        with_override(BillingDocumentPdf, :render_synthetic_original, ->(**) { raise "invalid archived bytes were regenerated" }) do
          assert_raises(BillingPgFileLab::IntegrityError) { call_workflow(kind, args) }
        end
      end
      assert_equal before, state
      assert_equal "synthetic_original_pdf", file_for(document).kind
    end

    test "direct archival #{kind} does not promote a legacy original_pdf" do
      args = arguments_for(kind)
      private_method = kind == :issue! ? :issue_document! : :credit_document!
      document = context { BillingWorkflow.send(private_method, **args) }
      legacy_bytes = context { BillingDocumentPdf.render_synthetic_original(document:).pdf }
      legacy_file = context do
        BillingDocumentFile.create!(shop: @scenario.fetch(:shop), billing_document: document,
          kind: "original_pdf", media_type: "application/pdf", content: legacy_bytes,
          byte_size: legacy_bytes.bytesize, sha256: Digest::SHA256.hexdigest(legacy_bytes))
      end
      before = state

      with_override(BillingDocumentPdf, :render_synthetic_original, ->(**) { raise "legacy original was promoted" }) do
        assert_raises(BillingPgFileLab::MissingFile) { call_workflow(kind, args) }
      end
      assert_equal before, state
      assert_equal legacy_bytes, context { legacy_file.reload.content }
      assert_empty context { BillingDocumentFile.where(billing_document: document, kind: "synthetic_original_pdf") }
      assert_empty context { BillingDocumentFile.where(billing_document: document, kind: "definitive_original_pdf") }
    end
  end

  test "direct archival remains unavailable without the isolated guard" do
    args = arguments_for(:issue!)
    before = state
    previous = ENV.delete("BILLING_ISOLATED_TEST")
    assert_raises(BillingPgFileLab::Unavailable) { call_workflow(:issue!, args) }
    assert_equal before, state
  ensure
    ENV["BILLING_ISOLATED_TEST"] = previous if previous
  end
end
