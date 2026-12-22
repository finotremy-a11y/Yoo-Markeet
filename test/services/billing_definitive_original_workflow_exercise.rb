require_relative "billing_workflow_test"
require "pdf/reader"

class BillingDefinitiveOriginalWorkflowExercise < BillingWorkflowFixtures
  def with_override(target, name, replacement)
    original = target.method(name)
    target.define_singleton_method(name, replacement)
    yield
  ensure
    target.define_singleton_method(name, original) if original
  end

  def arguments_for(kind)
    key = SecureRandom.uuid
    if kind == :issue!
      return { actor: @scenario.fetch(:seller), draft_id: @scenario.fetch(:draft).id,
        version_id: @scenario.fetch(:version).id, request_key: key, legal_details: @scenario.fetch(:legal_details) }
    end

    invoice = issue
    line = context { invoice.billing_invoice_lines.first! }
    { actor: @scenario.fetch(:seller), invoice_id: invoice.id,
      lines: [ { original_line_id: line.id, quantity: "1" } ],
      expected: { base_cents: 100, tax_cents: 20, total_cents: 120 }, request_key: key,
      identity_confirmation: @scenario.fetch(:legal_details).slice(:issuer, :customer),
      credit_intention: "original_invoice" }
  end

  def call_service(kind, arguments)
    with_test_marker { context { BillingDefinitiveOriginalWorkflow.public_send(kind, **arguments) } }
  end

  def with_original_issuance_test_guard
    previous = ENV["BILLING_DEFINITIVE_ORIGINAL_ISSUANCE_TEST"]
    ENV["BILLING_DEFINITIVE_ORIGINAL_ISSUANCE_TEST"] = "1"
    with_test_marker { yield }
  ensure
    if previous
      ENV["BILLING_DEFINITIVE_ORIGINAL_ISSUANCE_TEST"] = previous
    else
      ENV.delete("BILLING_DEFINITIVE_ORIGINAL_ISSUANCE_TEST")
    end
  end

  def call_original_issuance(kind, arguments, renderer: nil)
    with_original_issuance_test_guard do
      if renderer
        with_override(BillingDocumentPdf, :render_test_definitive_candidate, renderer) do
          context { BillingOriginalIssuanceWorkflow.public_send(kind, **arguments) }
        end
      else
        context { BillingOriginalIssuanceWorkflow.public_send(kind, **arguments) }
      end
    end
  end

  def original_issuance_arguments_for(kind)
    return arguments_for(:issue!) if kind == :issue!

    invoice = call_original_issuance(:issue!, arguments_for(:issue!))
    line = context { invoice.billing_invoice_lines.first! }
    { actor: @scenario.fetch(:seller), invoice_id: invoice.id,
      lines: [ { original_line_id: line.id, quantity: "1" } ],
      expected: { base_cents: 100, tax_cents: 20, total_cents: 120 },
      request_key: SecureRandom.uuid,
      identity_confirmation: @scenario.fetch(:legal_details).slice(:issuer, :customer),
      credit_intention: "original_invoice" }
  end

  def with_test_marker
    previous = ENV["BILLING_DEFINITIVE_ORIGINAL_TEST"]
    ENV["BILLING_DEFINITIVE_ORIGINAL_TEST"] = "1"
    yield
  ensure
    if previous
      ENV["BILLING_DEFINITIVE_ORIGINAL_TEST"] = previous
    else
      ENV.delete("BILLING_DEFINITIVE_ORIGINAL_TEST")
    end
  end

  def without_environment_variable(name)
    previous = ENV.delete(name)
    yield
  ensure
    ENV.delete(name)
    ENV[name] = previous if previous
  end

  def assert_unmarked_candidate_refused(document)
    assert_raises(BillingDocumentPdf::FeatureDisabled) do
      BillingDocumentPdf.render_test_unmarked_candidate(document:)
    end
    assert_raises(BillingDocumentPdf::FeatureDisabled) do
      BillingDocumentPdf.send(:render_document, document:, render_mode: :definitive_test_unmarked_candidate)
    end
  end

  def call_without_test_guard(kind, arguments)
    previous = ENV.delete("BILLING_DEFINITIVE_ORIGINAL_TEST")
    context { BillingDefinitiveOriginalWorkflow.public_send(kind, **arguments) }
  ensure
    ENV["BILLING_DEFINITIVE_ORIGINAL_TEST"] = previous if previous
  end

  def call_document_builder(kind, arguments)
    method = kind == :issue! ? :issue_document! : :credit_document!
    context { BillingWorkflow.send(method, **arguments) }
  end

  def state
    context { [ BillingDocument.count, BillingDocumentFile.count, @issuer.reload.next_number ] }
  end

  def definitive_file(document)
    context { BillingDocumentFile.find_by!(billing_document: document, kind: "definitive_original_pdf") }
  end

  def assert_test_archive(document)
    file = definitive_file(document)
    assert_equal file.content.bytesize, file.byte_size
    assert_equal file.content, file.verified_bytes!
    text = PDF::Reader.new(StringIO.new(file.content)).pages.map(&:text)
    text.each do |page|
      assert_includes page, "ÉPREUVE DE RENDU — TEST — NON VALABLE"
      assert_not_includes page, "SPÉCIMEN"
      assert_not_includes page, "ORIGINAL SYNTHÉTIQUE"
    end
    file
  end

  [ :issue!, :credit! ].each do |kind|
    [ :generation, :insertion ].each do |failure|
      test "definitive workflow test archive #{kind} #{failure} failure rolls back" do
        arguments = arguments_for(kind)
        before = state
        if failure == :generation
          with_override(BillingDocumentPdf, :render_test_definitive_candidate,
            ->(**) { raise BillingDocumentPdf::MissingData.new([ :synthetic_test ]) }) do
            assert_raises(BillingDocumentPdf::MissingData) { call_service(kind, arguments) }
          end
        else
          create = BillingDocumentFile.method(:create!)
          with_override(BillingDocumentFile, :create!, ->(**attributes) {
            create.call(**attributes)
            BillingDocumentFile.lease_connection.execute("SELECT 1 / 0")
          }) do
            assert_raises(ActiveRecord::StatementInvalid) { call_service(kind, arguments) }
          end
        end

        assert_equal before, state
        document = call_service(kind, arguments)
        assert_equal before.zip([ 1, 1, 1 ]).map(&:sum), state
        assert_test_archive(document)
      end
    end

    test "definitive workflow test archive #{kind} replays exact bytes after lost commit acknowledgement" do
      arguments = arguments_for(kind)
      before = state
      transaction = BillingDocument.method(:transaction)
      lost_acknowledgement = lambda do |*values, **options, &block|
        transaction.call(*values, **options, &block)
        raise ActiveRecord::ConnectionNotEstablished, "synthetic lost commit acknowledgement"
      end
      with_override(BillingDocument, :transaction, lost_acknowledgement) do
        assert_raises(ActiveRecord::ConnectionNotEstablished) { call_service(kind, arguments) }
      end

      assert_equal before.zip([ 1, 1, 1 ]).map(&:sum), state
      document = context { BillingDocument.find_by!(request_key: arguments.fetch(:request_key)) }
      original = assert_test_archive(document)
      bytes = original.content
      with_override(BillingDocumentPdf, :render_test_definitive_candidate, ->(**) { raise "retry regenerated the file" }) do
        retried = call_service(kind, arguments)
        assert_equal document.id, retried.id
      end
      assert_equal original.id, definitive_file(document).id
      assert_equal bytes, definitive_file(document).content
      assert_equal before.zip([ 1, 1, 1 ]).map(&:sum), state
    end

    test "definitive workflow test archive #{kind} refuses an existing document without its archive" do
      arguments = arguments_for(kind)
      document = call_document_builder(kind, arguments)
      before = state
      fingerprint = context do
        BillingDocument.where(id: document.id).pick(Arel.sql("xmin::text"), Arel.sql("md5(to_jsonb(billing_documents)::text)"))
      end

      assert_raises(BillingPgFileLab::MissingFile) { call_service(kind, arguments) }
      assert_equal before, state
      assert_equal fingerprint, context {
        BillingDocument.where(id: document.id).pick(Arel.sql("xmin::text"), Arel.sql("md5(to_jsonb(billing_documents)::text)"))
      }
      assert_empty context { BillingDocumentFile.where(billing_document: document) }
    end

    test "definitive workflow test archive #{kind} refuses an altered archive without regeneration" do
      arguments = arguments_for(kind)
      document = call_service(kind, arguments)
      original = definitive_file(document)
      before = state
      find_file = BillingDocumentFile.method(:find_by)
      corrupted_lookup = lambda do |*values, **options|
        file = find_file.call(*values, **options)
        if file && options[:kind] == "definitive_original_pdf"
          file.define_singleton_method(:verified_bytes!) { raise BillingPgFileLab::IntegrityError }
        end
        file
      end

      with_override(BillingDocumentFile, :find_by, corrupted_lookup) do
        with_override(BillingDocumentPdf, :render_test_definitive_candidate, ->(**) { raise "altered file was regenerated" }) do
          assert_raises(BillingPgFileLab::IntegrityError) { call_service(kind, arguments) }
        end
      end
      assert_equal before, state
      assert_equal [ "definitive_original_pdf", original.content ],
        context { original.reload.attributes.values_at("kind", "content") }
    end

    test "definitive workflow test archive #{kind} never promotes an existing synthetic archive" do
      arguments = arguments_for(kind)
      synthetic_document = context { BillingWorkflow.public_send(kind, **arguments) }
      synthetic_file = context do
        BillingDocumentFile.find_by!(billing_document: synthetic_document, kind: "synthetic_original_pdf")
      end
      original = synthetic_file.content
      before = state

      assert_raises(BillingPgFileLab::MissingFile) { call_service(kind, arguments) }
      assert_equal before, state
      assert_equal [ "synthetic_original_pdf", original ],
        context { synthetic_file.reload.attributes.values_at("kind", "content") }
      assert_empty context { BillingDocumentFile.where(billing_document: synthetic_document, kind: "definitive_original_pdf") }
    end

    test "definitive workflow test archive #{kind} never promotes a legacy original_pdf" do
      arguments = arguments_for(kind)
      document = call_document_builder(kind, arguments)
      legacy_bytes = context { BillingDocumentPdf.render_synthetic_original(document:).pdf }
      legacy_file = context do
        BillingDocumentFile.create!(shop: @scenario.fetch(:shop), billing_document: document,
          kind: "original_pdf", media_type: "application/pdf", content: legacy_bytes,
          byte_size: legacy_bytes.bytesize, sha256: Digest::SHA256.hexdigest(legacy_bytes))
      end
      before = state

      assert_raises(BillingPgFileLab::MissingFile) { call_service(kind, arguments) }
      assert_equal before, state
      assert_equal [ "original_pdf", legacy_bytes ],
        context { legacy_file.reload.attributes.values_at("kind", "content") }
      assert_empty context { BillingDocumentFile.where(billing_document: document, kind: "definitive_original_pdf") }
    end

    test "definitive workflow candidate #{kind} renders frozen document details with a test mark" do
      arguments = arguments_for(kind)
      document = call_service(kind, arguments)
      pdf = with_test_marker do
        context { BillingDocumentPdf.render_test_definitive_candidate(document:).pdf }
      end
      text = PDF::Reader.new(StringIO.new(pdf)).pages.map(&:text)
      text.each do |page|
        assert_includes page, "ÉPREUVE DE RENDU — TEST — NON VALABLE"
        assert_includes page, document.number.to_s
        assert_includes page, "Synthetic issuer"
      end
      if kind == :credit!
        invoice = context { BillingDocument.find(document.original_invoice_id) }
        assert_includes text.join("\n"), "Facture d’origine n° #{invoice.number}"
      else
        assert_includes text.join("\n"), "Synthetic customer"
      end
    end

    test "unmarked test candidate #{kind} renders only in memory and preserves the marked archive" do
      arguments = arguments_for(kind)
      document = call_service(kind, arguments)
      archive = assert_test_archive(document)
      archived_bytes = archive.content
      before = state

      pdf = with_test_marker do
        context { BillingDocumentPdf.render_test_unmarked_candidate(document:).pdf }
      end
      text = PDF::Reader.new(StringIO.new(pdf)).pages.map(&:text).join("\n")

      assert_includes text, document.number.to_s
      assert_includes text, "Synthetic issuer"
      assert_includes text, "Synthetic customer"
      assert_not_includes text, "TEST"
      assert_not_includes text, "ÉPREUVE DE RENDU"
      assert_not_includes text, "ORIGINAL SYNTHÉTIQUE"
      assert_not_includes text, "SPÉCIMEN"
      assert_not_includes text, "Données à vérifier"
      assert_not_includes text, "Représentation de test"
      assert_equal before, state
      assert_equal archived_bytes, definitive_file(document).content
      assert_test_archive(document)
    end
  end

  test "definitive workflow candidate renders from the frozen snapshot after source changes" do
    arguments = arguments_for(:issue!)
    document = call_service(:issue!, arguments)
    frozen_customer_name = document.legal_snapshot.dig("customer", "name")
    context { @customer.update!(name: "Changed after issue") }
    pdf = with_test_marker do
      context { BillingDocumentPdf.render_test_definitive_candidate(document:).pdf }
    end
    text = PDF::Reader.new(StringIO.new(pdf)).pages.map(&:text).join("\n")

    assert_includes text, frozen_customer_name
    assert_not_includes text, "Changed after issue"
  end

  test "definitive workflow candidate renderer requires the isolated test marker" do
    arguments = arguments_for(:issue!)
    document = issue(key: arguments.fetch(:request_key))

    assert_raises(BillingDocumentPdf::FeatureDisabled) do
      context { BillingDocumentPdf.render_test_definitive_candidate(document:) }
    end
  end

  test "unmarked candidate renderer refuses calls outside the isolated test frame" do
    arguments = arguments_for(:issue!)
    document = issue(key: arguments.fetch(:request_key))

    with_override(Rails, :env, -> { ActiveSupport::StringInquirer.new("production") }) do
      with_test_marker { assert_unmarked_candidate_refused(document) }
    end
    without_environment_variable("BILLING_ISOLATED_TEST") do
      with_test_marker { assert_unmarked_candidate_refused(document) }
    end
    without_environment_variable("BILLING_DEFINITIVE_ORIGINAL_TEST") do
      assert_unmarked_candidate_refused(document)
    end
  end

  def concurrent_calls(kind, argument_sets, workflow: BillingDefinitiveOriginalWorkflow)
    ready = Queue.new
    start = Queue.new
    threads = argument_sets.map do |arguments|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          start.pop
          begin
            document = context do
              workflow.public_send(kind, **arguments)
            end
            [ :created, document.id ]
          rescue BillingWorkflow::Invalid => error
            [ :refused, error.code ]
          end
        end
      end
    end

    with_test_marker do
      argument_sets.size.times { Timeout.timeout(10) { ready.pop } }
      argument_sets.size.times { start << true }
      threads.map { |thread| Timeout.timeout(20) { thread.value } }
    end
  ensure
    threads&.each { |thread| thread.join(20) }
  end

  test "definitive workflow invoice concurrency with distinct keys allows only one issue" do
    first = arguments_for(:issue!)
    second = first.merge(request_key: SecureRandom.uuid)
    before = state

    outcomes = concurrent_calls(:issue!, [ first, second ])

    assert_equal 1, outcomes.count { |outcome| outcome.first == :created }
    assert_includes outcomes, [ :refused, :invoice_exists ]
    assert_equal before.zip([ 1, 1, 1 ]).map(&:sum), state
    document = context { BillingDocument.find_by!(invoice_draft_id: @scenario.fetch(:draft).id, kind: "invoice") }
    assert_test_archive(document)
  end

  test "definitive workflow invoice concurrency with the same key reuses one issue" do
    first = arguments_for(:issue!)
    second = first.dup
    before = state

    outcomes = concurrent_calls(:issue!, [ first, second ])

    assert_equal 2, outcomes.count { |outcome| outcome.first == :created }
    document_ids = outcomes.map(&:last)
    assert_equal 1, document_ids.uniq.size
    assert_equal before.zip([ 1, 1, 1 ]).map(&:sum), state
    document = context { BillingDocument.find(document_ids.first) }
    assert_test_archive(document)
  end

  test "definitive workflow concurrency permits distinct legitimate partial credits" do
    first = arguments_for(:credit!)
    first[:lines] = [ first.fetch(:lines).first.merge(quantity: "0.5") ]
    first[:expected] = { base_cents: 50, tax_cents: 10, total_cents: 60 }
    second = first.merge(request_key: SecureRandom.uuid, lines: first.fetch(:lines).map(&:dup),
      expected: first.fetch(:expected).dup)
    before = state

    outcomes = concurrent_calls(:credit!, [ first, second ])

    assert_equal 2, outcomes.count { |outcome| outcome.first == :created }
    assert_equal before.zip([ 2, 2, 2 ]).map(&:sum), state
    invoice = context { BillingDocument.find(first.fetch(:invoice_id)) }
    credits = context { BillingDocument.where(kind: "credit", original_invoice: invoice).order(:id).to_a }
    assert_equal 2, credits.size
    credits.each { |credit_document| assert_test_archive(credit_document) }
    credited_quantity = context do
      BillingCreditLine.where(original_invoice: invoice, billing_invoice_line_id: first.fetch(:lines).first.fetch(:original_line_id))
        .sum(:quantity)
    end
    assert_equal BigDecimal("1"), credited_quantity
  end

  [ :issue!, :credit! ].each do |kind|
    test "new original issuance #{kind} rolls back and preserves numbering on render failure" do
      arguments = original_issuance_arguments_for(kind)
      before = state

      error = assert_raises(BillingDocumentPdf::MissingData) do
        call_original_issuance(kind, arguments,
          renderer: ->(document:) { raise BillingDocumentPdf::MissingData.new([ :synthetic_test ]) })
      end

      assert_equal [ :synthetic_test ], error.fields
      assert_equal before, state
    end

    test "new original issuance #{kind} rolls back document, archive and number on archive failure" do
      arguments = original_issuance_arguments_for(kind)
      before = state
      create = BillingDocumentFile.method(:create!)

      with_override(BillingDocumentFile, :create!, lambda { |*values, **options|
        create.call(*values, **options)
        raise IOError, "synthetic archive insert failure"
      }) do
        assert_raises(IOError) { call_original_issuance(kind, arguments) }
      end

      assert_equal before, state
      document = call_original_issuance(kind, arguments)
      assert_equal before.zip([ 1, 1, 1 ]).map(&:sum), state
      assert_test_archive(document)
    end

    test "new original issuance #{kind} replays exact archived bytes for the same key" do
      arguments = original_issuance_arguments_for(kind)
      before = state
      document = call_original_issuance(kind, arguments)
      file = definitive_file(document)
      bytes = file.content
      after_issue = state

      replay = call_original_issuance(kind, arguments,
        renderer: ->(**) { raise "idempotent replay regenerated the original" })

      assert_equal document.id, replay.id
      assert_equal before.zip([ 1, 1, 1 ]).map(&:sum), after_issue
      assert_equal after_issue, state
      assert_equal file.id, definitive_file(replay).id
      assert_equal bytes, definitive_file(replay).content
      assert_test_archive(replay)
    end

    test "new original issuance #{kind} refuses a missing archive without regeneration" do
      arguments = original_issuance_arguments_for(kind)
      document = call_original_issuance(kind, arguments)
      before = state
      find_file = BillingDocumentFile.method(:find_by)

      with_override(BillingDocumentFile, :find_by, lambda { |*values, **options|
        if options[:billing_document]&.id == document.id && options[:kind] == "definitive_original_pdf"
          nil
        else
          find_file.call(*values, **options)
        end
      }) do
        assert_raises(BillingDocumentFileArchive::MissingFile) do
          call_original_issuance(kind, arguments, renderer: ->(**) { raise "missing archive was regenerated" })
        end
      end

      assert_equal before, state
    end

    test "new original issuance #{kind} refuses an altered archive without regeneration" do
      arguments = original_issuance_arguments_for(kind)
      document = call_original_issuance(kind, arguments)
      file = definitive_file(document)
      before = state
      find_file = BillingDocumentFile.method(:find_by)

      with_override(BillingDocumentFile, :find_by, lambda { |*values, **options|
        found = find_file.call(*values, **options)
        if found&.id == file.id
          found.define_singleton_method(:verified_bytes!) { raise BillingDocumentFileArchive::IntegrityError }
        end
        found
      }) do
        assert_raises(BillingDocumentFileArchive::IntegrityError) do
          call_original_issuance(kind, arguments, renderer: ->(**) { raise "altered archive was regenerated" })
        end
      end

      assert_equal before, state
      assert_equal file.content, definitive_file(document).content
    end

    test "new original issuance #{kind} serializes same-key concurrency without consuming another number" do
      arguments = original_issuance_arguments_for(kind)
      before = state
      outcomes = with_original_issuance_test_guard do
        concurrent_calls(kind, [ arguments, arguments.dup ], workflow: BillingOriginalIssuanceWorkflow)
      end

      assert_equal 2, outcomes.count { |outcome| outcome.first == :created }
      document_ids = outcomes.map(&:last)
      assert_equal 1, document_ids.uniq.size
      assert_equal before.zip([ 1, 1, 1 ]).map(&:sum), state
      document = context { BillingDocument.find(document_ids.first) }
      assert_test_archive(document)
    end
  end

  test "new original issuance invoice serializes distinct keys and consumes one number" do
    first = arguments_for(:issue!)
    second = first.merge(request_key: SecureRandom.uuid)
    before = state
    outcomes = with_original_issuance_test_guard do
      concurrent_calls(:issue!, [ first, second ], workflow: BillingOriginalIssuanceWorkflow)
    end

    assert_equal 1, outcomes.count { |outcome| outcome.first == :created }
    assert_includes outcomes, [ :refused, :invoice_exists ]
    assert_equal before.zip([ 1, 1, 1 ]).map(&:sum), state
  end

  test "new original issuance allows concurrent distinct legitimate partial credits" do
    first = original_issuance_arguments_for(:credit!)
    first[:lines] = [ first.fetch(:lines).first.merge(quantity: "0.5") ]
    first[:expected] = { base_cents: 50, tax_cents: 10, total_cents: 60 }
    second = first.merge(request_key: SecureRandom.uuid, lines: first.fetch(:lines).map(&:dup),
      expected: first.fetch(:expected).dup)
    before = state
    outcomes = with_original_issuance_test_guard do
      concurrent_calls(:credit!, [ first, second ], workflow: BillingOriginalIssuanceWorkflow)
    end

    assert_equal 2, outcomes.count { |outcome| outcome.first == :created }
    assert_equal before.zip([ 2, 2, 2 ]).map(&:sum), state
    invoice = context { BillingDocument.find(first.fetch(:invoice_id)) }
    credits = context { BillingDocument.where(kind: "credit", original_invoice: invoice).order(:id).to_a }
    assert_equal 2, credits.size
    credits.each { |document| assert_test_archive(document) }
    credited_quantity = context do
      BillingCreditLine.where(original_invoice: invoice,
        billing_invoice_line_id: first.fetch(:lines).first.fetch(:original_line_id)).sum(:quantity)
    end
    assert_equal BigDecimal("1"), credited_quantity
  end

  test "new original issuance refuses a credit without a definitive original invoice archive" do
    arguments = arguments_for(:credit!)
    before = state

    assert_raises(BillingDocumentFileArchive::MissingFile) do
      call_original_issuance(:credit!, arguments, renderer: ->(**) { raise "credit renderer must not run" })
    end

    assert_equal before, state
  end

  test "production definitive renderer remains unavailable in isolated tests" do
    arguments = arguments_for(:issue!)
    document = call_document_builder(:issue!, arguments)
    before = state

    assert_raises(BillingDocumentPdf::FeatureDisabled) do
      context { BillingDocumentPdf.render_definitive_original(document:) }
    end
    without_environment_variable(BillingOriginalIssuanceWorkflow::TEST_GUARD) do
      assert_raises(BillingOriginalIssuanceWorkflow::Unavailable) do
        BillingOriginalIssuanceWorkflow.issue!(**arguments)
      end
    end
    assert_equal before, state
  end

  test "definitive workflow test archive remains closed without its isolated test marker" do
    arguments = arguments_for(:issue!)
    before = state

    assert_raises(BillingDefinitiveOriginalWorkflow::Unavailable) do
      call_without_test_guard(:issue!, arguments)
    end
    assert_equal before, state
  end

  test "definitive workflow test archive requires the billing feature guard" do
    arguments = arguments_for(:issue!)
    before = state
    Rails.configuration.x.billing_enabled = false

    assert_raises(BillingDefinitiveOriginalWorkflow::Unavailable) { call_service(:issue!, arguments) }
    assert_equal before, state
  ensure
    Rails.configuration.x.billing_enabled = true
  end
end
