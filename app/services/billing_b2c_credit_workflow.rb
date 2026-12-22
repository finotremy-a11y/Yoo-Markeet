require Rails.root.join("lib/billing_isolated_schema_guard")

# Synthetic total credits only. Uniqueness is serialized between callers of this
# workflow; it is not a database-wide guarantee against independent writers.
class BillingB2cCreditWorkflow
  class Unavailable < StandardError; end
  class Invalid < StandardError
    attr_reader :code

    def initialize(code)
      @code = code
      super(code.to_s)
    end
  end

  FLAG = "BILLING_B2C_CREDIT_WORKFLOW_TEST"
  FILE_KIND = "synthetic_original_pdf"
  REASONS = %w[goods_returned goods_not_delivered].freeze
  UUID = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/

  def self.issue!(actor:, order_id:, invoice_id:, request_key:, reason:, total_goods:, all_fees:)
    require_test_access!
    validate_identity!(actor:, order_id:, invoice_id:)
    unless request_key.is_a?(String) && UUID.match?(request_key) && REASONS.include?(reason) &&
        total_goods == true && all_fees == true
      raise Invalid.new(:invalid_declaration)
    end

    with_invoice!(actor:, order_id:, invoice_id:) do |user, order, invoice, fiscal|
      same_key = BillingDocument.find_by(shop_id: order.shop_id, request_key:)
      credits = BillingDocument.where(shop_id: order.shop_id, original_invoice_id: invoice.id).lock.to_a
      if same_key
        unless credits.one? && credits.first.id == same_key.id
          raise Invalid.new(:request_key_conflict)
        end
        verify_credit!(credit: same_key, invoice:, fiscal:, actor_id: user.id,
          request_key:, reason:)
        next same_key
      end
      raise Invalid.new(:credit_exists) if credits.any?

      BillingB2cInvoiceWorkflow.send(:verify_no_pending_changes!, order:)
      trace = handover_tip!(order:, invoice:, reason:)
      issuer = BillingWorkflow.send(:issuer_for!, Shop.find(order.shop_id), expected_id: invoice.billing_issuer_id)
      raise Invalid.new(:issuer_mismatch) unless issuer.fetch(:snapshot) == invoice.issuer_snapshot

      snapshot = {
        "format" => "b2c_test_total_credit_v1", "test" => true, "not_valid" => true,
        "actor_id" => user.id, "request_key" => request_key, "source_order_id" => order.id,
        "source_invoice_id" => invoice.id, "source_invoice_number" => invoice.number,
        "reason" => reason, "total_goods" => true, "all_fees" => true,
        "handover_trace_id" => trace.id, "declared_at" => Time.current.iso8601(6)
      }
      credit = BillingDocument.create!(
        shop_id: order.shop_id, billing_issuer_id: invoice.billing_issuer_id,
        kind: "credit", original_invoice_id: invoice.id, original_kind: "invoice",
        request_key:, number: BillingWorkflow.send(:take_number!, invoice.billing_issuer_id),
        amount_cents: invoice.amount_cents, issued_on: Time.current.in_time_zone("Paris").to_date,
        snapshot:, fiscal_snapshot: fiscal.deep_dup, issuer_snapshot: invoice.issuer_snapshot.deep_dup,
        legal_snapshot: { "version" => 1, "test" => true, "not_valid" => true,
          "customer_quality" => "consumer", "sale_country" => "FR" }
      )
      file = BillingDocumentFileArchive.send(:persist!, document: credit, kind: FILE_KIND, producer: ->(record) {
        bytes = BillingB2cCreditPdf.render(document: record, invoice:, fiscal:, reason:)
        BillingB2cCreditPdf.verify!(bytes)
      })
      verify_file!(document: credit, file:)
      credit
    end
  rescue ActiveRecord::RecordNotUnique => error
    raise Invalid.new(:issuance_conflict), cause: error
  end

  def self.read!(actor:, order_id:, invoice_id:, credit_id: nil)
    require_test_access!
    validate_identity!(actor:, order_id:, invoice_id:)
    BillingB2cInvoiceWorkflow.send(:with_selected_owner!, actor:) do |_user, shop|
      require_test_access!
      require_database_guards!
      invoice, fiscal = archived_invoice!(shop_id: shop.id, order_id:, invoice_id:)
      credits = BillingDocument.where(shop_id: shop.id, original_invoice_id: invoice.id).lock.to_a
      credit = credit_id.nil? ? (credits.sole if credits.one?) : credits.find { |item| item.id == credit_id }
      raise Invalid.new(:credit_unavailable) unless credit && credits.sum(&:amount_cents) <= invoice.amount_cents
      snapshot = credit.snapshot
      raise Invalid.new(:credit_unavailable) unless snapshot.is_a?(Hash) && REASONS.include?(snapshot["reason"])

      verify_credit!(credit:, invoice:, fiscal:, actor_id: nil,
        request_key: credit.request_key, reason: snapshot["reason"])
    end
  end

  def self.available?
    require_test_access!
    require_database_guards!
    BillingB2cInvoicePdf.translations_available? == true &&
      BillingB2cCreditPdf.translations_available? == true
  rescue Unavailable, BillingB2cInvoiceWorkflow::Unavailable
    false
  rescue StandardError => error
    Rails.logger.error("B2C credit availability check failed: #{error.class}")
    false
  end

  def self.require_test_access!
    flags = [ FLAG, "BILLING_B2C_INVOICE_WORKFLOW_TEST", "BILLING_B2C_HANDOVER_TEST",
      "BILLING_B2C_CHECKOUT_TEST", "BILLING_B2C_FISCAL_CALCULATION_TEST" ]
    unless Rails.env.test? && ENV["BILLING_ISOLATED_TEST"] == "1" &&
        flags.all? { |flag| ENV[flag] == "1" } && BillingFeature.enabled?
      raise Unavailable, "B2C credit requires the isolated test opt-in"
    end

    BillingIsolatedSchemaGuard.verify!
  rescue BillingIsolatedSchemaGuard::Unavailable => error
    raise Unavailable, error.message, cause: error
  end

  def self.validate_identity!(actor:, order_id:, invoice_id:)
    unless actor.is_a?(User) && [ actor.id, order_id, invoice_id ].all? { |id| id.is_a?(Integer) && id.positive? }
      raise Invalid.new(:invalid_request)
    end
    raise Invalid.new(:ambient_transaction) if ActiveRecord::Base.connection.transaction_open?
  end
  private_class_method :validate_identity!

  def self.with_invoice!(actor:, order_id:, invoice_id:)
    BillingB2cHandoverAccess.with_order!(actor_id: actor.id, order_id:) do |user, order, _items|
      require_test_access!
      BillingB2cInvoiceWorkflow.send(:require_selected_owner!, user:, shop_id: order.shop_id)
      require_database_guards!
      invoice, fiscal = archived_invoice!(shop_id: order.shop_id, order_id: order.id, invoice_id:)
      yield user, order, invoice, fiscal
    end
  rescue NoMethodError, ArgumentError => error
    raise Unavailable, "B2C invoice verification contract unavailable", cause: error
  end
  private_class_method :with_invoice!

  def self.archived_invoice!(shop_id:, order_id:, invoice_id:)
    invoice = BillingDocument.lock.find_by(id: invoice_id, shop_id:, b2c_order_id: order_id, kind: "invoice")
    unless invoice && BillingDocument.where(shop_id:, b2c_order_id: order_id, kind: "invoice").count == 1
      raise Invalid.new(:invoice_unavailable)
    end
    bytes = BillingB2cInvoiceWorkflow.send(:verify_archived_document!, document: invoice)
    files = BillingDocumentFile.where(shop_id:, billing_document_id: invoice.id).to_a
    unless files.one? && files.sole.kind == FILE_KIND && files.sole.media_type == "application/pdf" &&
        bytes.is_a?(String) && bytes.bytesize.between?(1, BillingDocumentFileArchive::MAX_BYTES)
      raise BillingDocumentFileArchive::InvalidFile
    end
    fiscal = invoice.fiscal_snapshot
    verify_fiscal_snapshot!(fiscal)
    unless invoice.billing_invoice_lines.none? && invoice.billing_invoice_fees.none? &&
        invoice.billing_document_deliveries.none? && invoice.issuer_snapshot.is_a?(Hash) &&
        invoice.amount_cents == fiscal.dig("totals", "total_cents")
      raise Invalid.new(:invoice_unavailable)
    end
    [ invoice, fiscal ]
  rescue NoMethodError, ArgumentError => error
    raise Unavailable, "B2C invoice verification contract unavailable", cause: error
  end
  private_class_method :archived_invoice!

  def self.verify_fiscal_snapshot!(fiscal)
    unless fiscal.is_a?(Hash) && fiscal.keys.sort ==
        %w[commercial_totals currency fees lines shop_id source_order_id totals].sort &&
        fiscal["lines"].is_a?(Array) && fiscal["lines"].any? && fiscal["fees"].is_a?(Array) &&
        fiscal["commercial_totals"].is_a?(Hash)
      raise Invalid.new(:invoice_fiscal_uncertain)
    end
    items = fiscal.fetch("lines").map { |line| line.fetch("item") }
    fee_cents = fiscal.fetch("commercial_totals").fetch("fee_cents")
    fee_basis = fiscal.fetch("fees").first&.dig("item", "price_basis")
    rebuilt = BillingFiscalCalculation.items!(items:, fee_cents:, fee_basis:)
    raise Invalid.new(:invoice_fiscal_uncertain) unless rebuilt == fiscal.slice("lines", "fees", "totals")
  rescue BillingFiscalCalculation::Invalid, KeyError, TypeError => error
    raise Invalid.new(:invoice_fiscal_uncertain), cause: error
  end
  private_class_method :verify_fiscal_snapshot!

  def self.handover_tip!(order:, invoice:, reason:)
    events = BillingB2cHandoverEvent.where(shop_id: order.shop_id, order_id: order.id).order(:id).lock.to_a
    index = events.index_by(&:id)
    source = index[invoice.b2c_handover_event_id]
    raise Invalid.new(:handover_uncertain) unless BillingB2cInvoiceWorkflow.send(:active_attestation?, source)

    current = source
    visited = []
    loop do
      raise Invalid.new(:handover_uncertain) if visited.include?(current.id)
      visited << current.id
      successors = events.select { |event| event.original_event_id == current.id }
      raise Invalid.new(:handover_uncertain) if successors.size > 1
      break if successors.empty?
      current = successors.sole
    end
    if reason == "goods_not_delivered"
      unless current.action == "invalidate" && current.items == [] &&
          events.none? { |event| BillingB2cInvoiceWorkflow.send(:active_attestation?, event) &&
            events.none? { |successor| successor.original_event_id == event.id } }
        raise Invalid.new(:handover_still_active)
      end
    elsif current.action != "invalidate" && !BillingB2cInvoiceWorkflow.send(:active_attestation?, current)
      raise Invalid.new(:handover_uncertain)
    end
    current
  end
  private_class_method :handover_tip!

  def self.verify_credit!(credit:, invoice:, fiscal:, actor_id:, request_key:, reason:)
    snapshot = credit.snapshot
    if snapshot.is_a?(Hash) && snapshot["format"] == "b2c_test_partial_credit_v1"
      raise Invalid.new(:request_key_conflict) unless reason == snapshot["reason"]
      return BillingB2cPartialCreditWorkflow.verify!(credit:, invoice:, invoice_fiscal: fiscal, actor_id:, request_key:)
    end
    valid_time = begin
      timestamp = snapshot.fetch("declared_at")
      timestamp.is_a?(String) && Time.iso8601(timestamp).iso8601(6) == timestamp
    rescue NoMethodError, KeyError, ArgumentError, TypeError
      false
    end
    unless snapshot.is_a?(Hash) && valid_time && credit.kind == "credit" &&
        snapshot["actor_id"].is_a?(Integer) && snapshot["actor_id"].positive? &&
        (actor_id.nil? || snapshot["actor_id"] == actor_id) &&
        snapshot.keys.sort == %w[actor_id all_fees declared_at format handover_trace_id not_valid reason
          request_key source_invoice_id source_invoice_number source_order_id test total_goods].sort &&
        credit.original_invoice_id == invoice.id && credit.original_kind == "invoice" &&
        credit.billing_issuer_id == invoice.billing_issuer_id && credit.issuer_snapshot == invoice.issuer_snapshot &&
        credit.amount_cents == invoice.amount_cents && credit.fiscal_snapshot == fiscal &&
        credit.legal_snapshot == { "version" => 1, "test" => true, "not_valid" => true,
          "customer_quality" => "consumer", "sale_country" => "FR" } &&
        snapshot.slice("format", "test", "not_valid", "actor_id", "request_key", "source_order_id",
          "source_invoice_id", "source_invoice_number", "reason", "total_goods", "all_fees") ==
          { "format" => "b2c_test_total_credit_v1", "test" => true, "not_valid" => true,
            "actor_id" => snapshot["actor_id"], "request_key" => request_key, "source_order_id" => invoice.b2c_order_id,
            "source_invoice_id" => invoice.id, "source_invoice_number" => invoice.number,
            "reason" => reason, "total_goods" => true, "all_fees" => true } &&
        credit.request_key == request_key && credit.billing_credit_lines.none? && credit.billing_credit_fees.none?
      raise Invalid.new(:request_key_conflict)
    end
    trace = BillingB2cHandoverEvent.find_by(id: snapshot["handover_trace_id"],
      shop_id: invoice.shop_id, order_id: invoice.b2c_order_id)
    valid_trace = trace && (trace.action == "invalidate" ||
      (reason == "goods_returned" && BillingB2cInvoiceWorkflow.send(:active_attestation?, trace)))
    raise Invalid.new(:handover_uncertain) unless valid_trace
    ancestors = {}
    cursor = trace
    while cursor
      raise Invalid.new(:handover_uncertain) if ancestors[cursor.id]
      ancestors[cursor.id] = true
      break if cursor.id == invoice.b2c_handover_event_id
      cursor = BillingB2cHandoverEvent.find_by(id: cursor.original_event_id,
        shop_id: invoice.shop_id, order_id: invoice.b2c_order_id)
    end
    unless cursor && trace.occurred_at <= Time.iso8601(snapshot.fetch("declared_at"))
      raise Invalid.new(:handover_uncertain)
    end

    files = BillingDocumentFile.where(shop_id: credit.shop_id, billing_document_id: credit.id).to_a
    raise BillingDocumentFileArchive::InvalidFile unless files.one?
    verify_file!(document: credit, file: files.sole)
  end
  private_class_method :verify_credit!

  def self.verify_file!(document:, file:)
    unless file.shop_id == document.shop_id && file.billing_document_id == document.id &&
        file.kind == FILE_KIND && file.media_type == "application/pdf"
      raise BillingDocumentFileArchive::InvalidFile
    end
    BillingB2cCreditPdf.verify!(file.verified_bytes!)
  end
  private_class_method :verify_file!

  def self.require_database_guards!
    BillingB2cInvoiceWorkflow.send(:require_database_guards!)
    safe = ActiveRecord::Base.connection.select_value(<<~SQL)
      SELECT current_setting('session_replication_role') = 'origin'
        AND current_schema() = 'public'
        AND NOT (SELECT rolsuper FROM pg_catalog.pg_roles WHERE rolname = current_user)
        AND NOT pg_catalog.has_parameter_privilege(current_user, 'session_replication_role', 'SET')
        AND NOT EXISTS (
          SELECT 1 FROM pg_catalog.pg_class c
          JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
          WHERE n.nspname = 'public' AND c.relname IN
            ('billing_documents', 'billing_document_files', 'billing_b2c_order_confirmations',
             'billing_b2c_handover_events')
            AND (pg_catalog.pg_has_role(current_user, c.relowner, 'MEMBER')
              OR pg_catalog.has_table_privilege(current_user, c.oid, 'TRUNCATE'))
        )
        AND NOT EXISTS (
          SELECT 1 FROM pg_catalog.pg_proc p
          JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
          WHERE n.nspname = 'public' AND p.proname IN
            ('prevent_billing_record_mutation', 'guard_b2c_handover_event', 'guard_b2c_credit_budgets')
            AND pg_catalog.pg_has_role(current_user, p.proowner, 'MEMBER')
        )
        AND EXISTS (
          SELECT 1 FROM pg_catalog.pg_proc p JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
          WHERE n.nspname = 'public' AND p.proname = 'prevent_billing_record_mutation'
            AND p.pronargs = 0 AND NOT p.prosecdef
            AND p.prorettype = 'pg_catalog.trigger'::regtype
            AND p.prolang = (SELECT oid FROM pg_catalog.pg_language WHERE lanname = 'plpgsql')
            AND p.proconfig IS NULL
            AND pg_catalog.md5(p.prosrc) = '6e5a45dab8220779408c4abc5fa2955e'
        )
        AND EXISTS (
          SELECT 1 FROM pg_catalog.pg_proc p JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
          WHERE n.nspname = 'public' AND p.proname = 'guard_b2c_handover_event'
            AND p.pronargs = 0 AND NOT p.prosecdef
            AND p.prorettype = 'pg_catalog.trigger'::regtype
            AND p.prolang = (SELECT oid FROM pg_catalog.pg_language WHERE lanname = 'plpgsql')
            AND p.proconfig = ARRAY['search_path=pg_catalog, pg_temp']::text[]
            AND pg_catalog.md5(p.prosrc) = 'd392340e8ce3f2bf842c193397f0cc53'
        )
        AND EXISTS (
          SELECT 1 FROM pg_catalog.pg_proc p JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
          JOIN pg_catalog.pg_trigger t ON t.tgfoid = p.oid
          JOIN pg_catalog.pg_class c ON c.oid = t.tgrelid
          WHERE n.nspname = 'public' AND p.proname = 'guard_b2c_credit_budgets'
            AND p.pronargs = 0 AND NOT p.prosecdef
            AND p.prorettype = 'pg_catalog.trigger'::regtype
            AND p.prolang = (SELECT oid FROM pg_catalog.pg_language WHERE lanname = 'plpgsql')
            AND p.proconfig = ARRAY['search_path=pg_catalog, pg_temp']::text[]
            AND pg_catalog.md5(p.prosrc) = '3f7656b477e867beb196b773d05482f6'
            AND c.relname = 'billing_documents' AND c.relnamespace = n.oid
            AND t.tgname = 'b2c_credit_budgets' AND NOT t.tgisinternal
            AND t.tgtype = 7 AND t.tgenabled = 'A' AND t.tgqual IS NULL AND t.tgnargs = 0
        )
    SQL
    raise Unavailable, "Required SQL protections are not effective" unless safe == true
  rescue ActiveRecord::StatementInvalid, BillingWorkflow::SchemaUnavailable => error
    raise Unavailable, "Required SQL protections cannot be verified", cause: error
  end
  private_class_method :require_database_guards!
end
