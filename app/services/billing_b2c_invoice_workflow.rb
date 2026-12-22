require Rails.root.join("lib/billing_isolated_schema_guard")

class BillingB2cInvoiceWorkflow
  class Unavailable < StandardError; end

  class Invalid < StandardError
    attr_reader :code

    def initialize(code)
      @code = code
      super(code.to_s)
    end
  end

  FLAG = "BILLING_B2C_INVOICE_WORKFLOW_TEST"
  FILE_KIND = "synthetic_original_pdf"
  UUID = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/

  def self.issue!(actor:, order_id:, request_key:, pickup_invoice_requested:)
    require_test_access!
    BillingB2cFollowupGuard.verify! if ENV[BillingB2cFollowupGuard::FLAG] == "1"
    raise Invalid.new(:invalid_request) unless actor.is_a?(User) && positive_id?(actor.id) &&
      positive_id?(order_id) && request_key.is_a?(String) && UUID.match?(request_key) &&
      [ true, false ].include?(pickup_invoice_requested)
    raise Invalid.new(:ambient_transaction) if ActiveRecord::Base.connection.transaction_open?

    BillingB2cHandoverAccess.with_order!(actor_id: actor.id, order_id:) do |user, scoped_order, _locked_items|
      require_test_access!
      BillingB2cFollowupGuard.verify! if ENV[BillingB2cFollowupGuard::FLAG] == "1"
      require_selected_owner!(user:, shop_id: scoped_order.shop_id)
      require_database_guards!
      order, items, confirmation, context, fulfillment = locked_source!(scoped_order:)

      existing = BillingDocument.find_by(shop_id: order.shop_id, request_key:)
      if existing
        fiscal = BillingB2cFiscalCalculation.invoice!(order:)
        verify_fiscal_source!(fiscal:, order:, items:, confirmation:)
        verify_replay!(existing:, actor: user, order:, items:, confirmation:, context:, fulfillment:, fiscal:,
          request_key:, pickup_invoice_requested:)
        next existing
      end
      if BillingDocument.where(shop_id: order.shop_id, b2c_order_id: order.id, kind: "invoice").exists?
        raise Invalid.new(:invoice_exists)
      end

      verify_pickup_declaration!(fulfillment:, context:, pickup_invoice_requested:)
      verify_no_pending_changes!(order:)
      handover = active_handover!(order:, items:)
      fiscal = BillingB2cFiscalCalculation.invoice!(order:)
      verify_fiscal_source!(fiscal:, order:, items:, confirmation:)
      shop = Shop.find(order.shop_id)
      issuer = BillingWorkflow.send(:issuer_for!, shop)
      number = BillingWorkflow.send(:take_number!, issuer.fetch(:id))
      amount = fiscal.dig("totals", "total_cents")
      raise Invalid.new(:invalid_invoice_total) unless amount.is_a?(Integer) && amount.positive?

      snapshot = document_snapshot(actor: user, order:, confirmation:, context:, fulfillment:,
        handover:, request_key:, shop_name: shop.name, pickup_invoice_requested:,
        declared_at: Time.current.iso8601(6))
      document = BillingDocument.create!(
        shop:,
        billing_issuer_id: issuer.fetch(:id),
        kind: "invoice",
        b2c_order_id: order.id,
        b2c_handover_event_id: handover.id,
        request_key:,
        number:,
        amount_cents: amount,
        issued_on: Time.current.in_time_zone("Paris").to_date,
        snapshot:,
        fiscal_snapshot: fiscal,
        issuer_snapshot: issuer.fetch(:snapshot),
        legal_snapshot: legal_snapshot
      )
      file = BillingDocumentFileArchive.send(:persist!, document:, kind: FILE_KIND, producer: lambda { |record|
        bytes = BillingB2cInvoicePdf.render(document: record, shop_name: shop.name, fulfillment:, fiscal:)
        BillingB2cInvoicePdf.verify!(bytes)
        bytes
      })
      verify_file!(document:, file:)
      document
    end
  rescue BillingB2cFiscalCalculation::Invalid => error
    raise Invalid.new(error.code), cause: error
  rescue BillingB2cHandover::Invalid => error
    raise Invalid.new(:handover_unavailable), cause: error
  rescue OrderSubmission::InvalidConfirmation => error
    raise Invalid.new(:invalid_checkout_confirmation), cause: error
  rescue ActiveRecord::RecordNotUnique => error
    raise Invalid.new(:issuance_conflict), cause: error
  end

  def self.locked_source!(scoped_order:)
    order = Order.select(
      :id, :shop_id, :status, :anonymized_at, :professional_customer_id, :user_id, :summary,
      :subtotal_cents, :fee_cents, :total_cents, :fee_price_basis, :confirmed_fulfillment,
      :confirmed_fulfillment_at
    ).lock.find(scoped_order.id)
    items = OrderItem.select(
      :id, :shop_id, :order_id, :product_id, :product_name, :quantity, :unit_code, :minimum_quantity,
      :quantity_step, :unit_price_cents, :line_total_cents, :price_rule, :tax_rate_percent,
      :tax_treatment, :tax_legal_reference, :price_basis
    ).where(shop_id: order.shop_id, order_id: order.id).order(:id).lock.to_a
    order.association(:order_items).target = items
    order.association(:order_items).loaded!
    confirmation, context, fulfillment = verified_source!(order:, items:)
    [ order, items, confirmation, context, fulfillment ]
  end
  private_class_method :locked_source!

  def self.read!(actor:, order_id:)
    require_test_access!
    raise Invalid.new(:invalid_request) unless actor.is_a?(User) && positive_id?(actor.id) && positive_id?(order_id)
    raise Invalid.new(:ambient_transaction) if ActiveRecord::Base.connection.transaction_open?

    with_selected_owner!(actor:) do |_user, shop|
      require_test_access!
      require_database_guards!
      document = BillingDocument.lock.find_by(shop_id: shop.id, b2c_order_id: order_id, kind: "invoice")
      raise Invalid.new(:invoice_not_found) unless document

      verify_archived_document!(document:)
    end
  end

  def self.available?
    require_test_access!
    require_database_guards!
    BillingB2cInvoicePdf.translations_available? == true
  rescue Unavailable
    false
  rescue StandardError => error
    Rails.logger.error("B2C invoice availability check failed: #{error.class}")
    false
  end

  def self.verified_source!(order:, items:)
    raise Invalid.new(:order_unavailable) unless %w[ready in_delivery delivered].include?(order.status) &&
      order.anonymized_at.nil? &&
      order.professional_customer_id.nil? && items.any? &&
      items.all? { |item| item.order_id == order.id && item.shop_id == order.shop_id && positive_id?(item.id) }

    summary = order.summary
    raise Invalid.new(:order_snapshot_mismatch) unless summary.is_a?(Hash) && summary["professional"].nil?
    context = BillingB2cCheckoutContext.normalize!(summary["b2c_document_context"])
    unless context.is_a?(Hash) && context["customer_kind"] == "consumer" && context["sale_country"] == "france"
      raise Invalid.new(:consumer_or_country_unconfirmed)
    end

    expected_snapshot = {
      "items" => summary.fetch("items"),
      "subtotal_cents" => summary.fetch("subtotal_cents"),
      "fee_cents" => summary.fetch("fee_cents"),
      "total_cents" => summary.fetch("total_cents"),
      "b2c_document_context" => context,
      "point" => summary.fetch("point").slice("mode", "name", "location"),
      "slot" => summary.fetch("slot").slice("starts_at", "ends_at")
    }
    confirmation = BillingB2cOrderConfirmation.find_by(shop_id: order.shop_id, order_id: order.id)
    unless confirmation && confirmation.actor_id == order.user_id && confirmation.snapshot == expected_snapshot
      raise Invalid.new(:confirmation_mismatch)
    end
    confirmation.verified_bytes!
    raise Invalid.new(:fee_basis_mismatch) unless order.fee_price_basis == summary["fee_price_basis"]

    verify_order_lines!(order:, items:, summary:)
    fulfillment = verified_fulfillment!(order:, context:, confirmed_snapshot: expected_snapshot)
    [ confirmation, context, fulfillment ]
  rescue KeyError, TypeError, ArgumentError => error
    raise Invalid.new(:incomplete_order_source), cause: error
  end
  private_class_method :verified_source!

  def self.verify_order_lines!(order:, items:, summary:)
    expected_items = summary.fetch("items")
    unless expected_items.is_a?(Array) && expected_items.any? && expected_items.all? { |item| item.is_a?(Hash) } &&
        expected_items.map { |item| item["product_id"] }.uniq.size == expected_items.size
      raise Invalid.new(:order_line_mismatch)
    end

    actual_items = items.map do |item|
      {
        "product_id" => item.product_id,
        "name" => item.product_name,
        "quantity" => canonical_decimal(item.quantity),
        "unit_code" => item.unit_code,
        "minimum_quantity" => canonical_decimal(item.minimum_quantity),
        "quantity_step" => canonical_decimal(item.quantity_step),
        "unit_price_cents" => item.unit_price_cents,
        "line_total_cents" => item.line_total_cents,
        "price_basis" => item.price_basis,
        "tax_rate_percent" => item.tax_rate_percent && canonical_decimal(item.tax_rate_percent),
        "tax_treatment" => item.tax_treatment,
        "tax_legal_reference" => item.tax_legal_reference,
        "price_rule" => item.price_rule
      }
    end
    expected_sorted = expected_items.sort_by { |item| item.fetch("product_id") }
    actual_sorted = actual_items.sort_by { |item| item.fetch("product_id") }
    unless expected_sorted == actual_sorted &&
        [ order.subtotal_cents, order.fee_cents, order.total_cents ].all? { |amount| amount.is_a?(Integer) && amount >= 0 } &&
        order.subtotal_cents == items.sum(&:line_total_cents) &&
        order.total_cents == order.subtotal_cents + order.fee_cents &&
        summary.values_at("subtotal_cents", "fee_cents", "total_cents") ==
          [ order.subtotal_cents, order.fee_cents, order.total_cents ]
      raise Invalid.new(:order_line_mismatch)
    end
  end
  private_class_method :verify_order_lines!

  def self.verified_fulfillment!(order:, context:, confirmed_snapshot:)
    point = confirmed_snapshot.fetch("point")
    confirmed = order.confirmed_fulfillment
    confirmed_point = confirmed.is_a?(Hash) && confirmed["point"]
    unless order.confirmed_fulfillment_at.present? && confirmed.is_a?(Hash) && confirmed_point.is_a?(Hash) &&
        confirmed_point.slice("mode", "name", "location") == point &&
        confirmed["slot_id"] == order.summary.fetch("slot_id") &&
        confirmed["slot"] == order.summary.fetch("slot")
      raise Invalid.new(:fulfillment_confirmation_mismatch)
    end

    mode = point["mode"]
    destination = context["delivery_destination"]
    case mode
    when "delivery"
      raise Invalid.new(:home_delivery_not_established) unless destination == "home"
    when "pickup"
      unless destination.nil? || destination == "not_applicable"
        raise Invalid.new(:fulfillment_context_conflict)
      end
    else
      raise Invalid.new(:unsupported_fulfillment)
    end

    { "mode" => mode, "delivery_destination" => destination }
  end
  private_class_method :verified_fulfillment!

  def self.verify_pickup_declaration!(fulfillment:, context:, pickup_invoice_requested:)
    if fulfillment.fetch("mode") == "pickup"
      unless context.fetch("invoice_request") == "requested" || pickup_invoice_requested
        raise Invalid.new(:pickup_not_requested)
      end
    elsif pickup_invoice_requested
      raise Invalid.new(:pickup_declaration_conflict)
    end
  end
  private_class_method :verify_pickup_declaration!

  def self.verify_no_pending_changes!(order:)
    pending = [
      [ OrderCancellationRequest, %w[pending accepted denied closed_by_refusal] ],
      [ OrderPriceProposal, %w[pending accepted denied voided] ],
      [ OrderFulfillmentProposal, %w[pending accepted denied withdrawn voided] ]
    ].any? do |model, known_statuses|
      rows = model.select(:id, :shop_id, :order_id, :status)
        .where(shop_id: order.shop_id, order_id: order.id).order(:id).lock.to_a
      rows.any? { |row| !known_statuses.include?(row.status) || row.status == "pending" }
    end
    raise Invalid.new(:pending_order_change) if pending
  rescue ActiveRecord::StatementInvalid => error
    raise Invalid.new(:order_change_state_unavailable), cause: error
  end
  private_class_method :verify_no_pending_changes!

  def self.verify_fiscal_source!(fiscal:, order:, items:, confirmation:)
    lines = fiscal.fetch("lines")
    expected_ids = items.map(&:id).sort
    unless fiscal["source_order_id"] == order.id && fiscal["shop_id"] == order.shop_id &&
        lines.is_a?(Array) && lines.map { |line| line.fetch("source_item_id") }.sort == expected_ids &&
        lines.map { |line| line.fetch("source_item_id") }.uniq.size == expected_ids.size &&
        fiscal.dig("commercial_totals", "total_cents") == order.total_cents &&
        confirmation.snapshot["total_cents"] == order.total_cents &&
        fiscal.dig("totals", "total_cents") == confirmation.snapshot["total_cents"]
      raise Invalid.new(:fiscal_source_mismatch)
    end
  rescue KeyError, TypeError => error
    raise Invalid.new(:fiscal_source_mismatch), cause: error
  end
  private_class_method :verify_fiscal_source!

  def self.active_handover!(order:, items:)
    event = BillingB2cHandoverEvent.active.find_by(shop_id: order.shop_id, order_id: order.id)
    if event.nil? && BillingB2cHandoverEvent.where(shop_id: order.shop_id, order_id: order.id)
        .order(id: :desc).first&.action == "invalidate"
      raise Invalid.new(:handover_invalidated)
    end
    validate_handover!(event:, order:, items:, active: true)
    event
  end
  private_class_method :active_handover!

  def self.validate_handover!(event:, order:, items:, active:)
    unless event && event.shop_id == order.shop_id && event.order_id == order.id &&
        UUID.match?(event.request_key.to_s) && active_attestation?(event)
      raise Invalid.new(:handover_missing_or_invalid)
    end
    expected = items.map { |item| { "order_item_id" => item.id, "quantity" => canonical_decimal(item.quantity) } }
      .sort_by { |line| line.fetch("order_item_id") }
    unless expected.any? && event.items == expected
      raise Invalid.new(:handover_line_mismatch)
    end

    if event.action == "record"
      raise Invalid.new(:handover_chain_invalid) unless event.original_event_id.nil?
    else
      predecessor = BillingB2cHandoverEvent.find_by(id: event.original_event_id, shop_id: order.shop_id,
        order_id: order.id)
      valid = event.action == "amend" ? predecessor&.action == "invalidate" : active_attestation?(predecessor)
      raise Invalid.new(:handover_chain_invalid) unless valid
    end
    raise Invalid.new(:handover_no_longer_active) if active && !event.active?
  end
  private_class_method :validate_handover!

  def self.active_attestation?(event)
    event && (%w[record correct].include?(event.action) ||
      (event.action == "amend" && event.reason == "attestation_error"))
  end
  private_class_method :active_attestation?

  def self.verify_replay!(existing:, actor:, order:, items:, confirmation:, context:, fulfillment:, fiscal:,
      request_key:, pickup_invoice_requested:)
    verify_pickup_declaration!(fulfillment:, context:, pickup_invoice_requested:)
    handover = BillingB2cHandoverEvent.find_by(id: existing.b2c_handover_event_id,
      shop_id: order.shop_id, order_id: order.id)
    validate_handover!(event: handover, order:, items:, active: false)
    snapshot = existing.snapshot
    expected_snapshot_keys = %w[
      actor_id confirmation_id confirmation_sha256 customer_kind format fulfillment handover_event_id
      not_valid pickup_invoice_request request_key sale_country shop_name source_order_id source_shop_id test
    ]
    declaration = snapshot.is_a?(Hash) && snapshot["pickup_invoice_request"]
    unless existing.kind == "invoice" && existing.b2c_order_id == order.id &&
        existing.b2c_handover_event_id == handover.id && existing.invoice_draft_id.nil? &&
        existing.invoice_draft_version_id.nil? && existing.original_invoice_id.nil? &&
        existing.original_kind.nil? && snapshot.is_a?(Hash) && snapshot.keys.sort == expected_snapshot_keys.sort &&
        snapshot["format"] == "b2c_test_invoice_v1" && snapshot["test"] == true &&
        snapshot["not_valid"] == true && snapshot["actor_id"] == actor.id &&
        snapshot["request_key"] == request_key && snapshot["source_order_id"] == order.id &&
        snapshot["source_shop_id"] == order.shop_id &&
        snapshot["confirmation_id"] == confirmation.id &&
        snapshot["confirmation_sha256"] == confirmation.sha256 &&
        snapshot["handover_event_id"] == handover.id &&
        snapshot["fulfillment"] == fulfillment &&
        declaration.is_a?(Hash) && declaration.keys.sort == %w[actor_id declared_at requested].sort &&
        declaration["requested"] == pickup_invoice_requested && declaration["actor_id"] == actor.id &&
        valid_declaration_timestamp?(declaration["declared_at"]) && snapshot["shop_name"].is_a?(String) &&
        snapshot["customer_kind"] == context["customer_kind"] &&
        snapshot["sale_country"] == context["sale_country"] &&
        existing.fiscal_snapshot == fiscal && existing.legal_snapshot == legal_snapshot &&
        existing.amount_cents == fiscal.dig("totals", "total_cents")
      raise Invalid.new(:request_key_conflict)
    end

    files = BillingDocumentFile.where(shop_id: order.shop_id, billing_document_id: existing.id).to_a
    unless files.size == 1 && files.sole.kind == FILE_KIND
      raise BillingDocumentFileArchive::InvalidFile
    end
    file = BillingDocumentFileArchive.send(:persist!, document: existing, kind: FILE_KIND, producer: nil)
    verify_file!(document: existing, file:)
  end
  private_class_method :verify_replay!

  def self.verify_archived_document!(document:)
    snapshot = document.snapshot
    expected_keys = %w[
      actor_id confirmation_id confirmation_sha256 customer_kind format fulfillment handover_event_id
      not_valid pickup_invoice_request request_key sale_country shop_name source_order_id source_shop_id test
    ]
    unless document.kind == "invoice" && document.b2c_order_id.is_a?(Integer) &&
        document.b2c_handover_event_id.is_a?(Integer) && document.invoice_draft_id.nil? &&
        document.invoice_draft_version_id.nil? && document.original_invoice_id.nil? && document.original_kind.nil? &&
        snapshot.is_a?(Hash) && snapshot.keys.sort == expected_keys.sort &&
        snapshot["format"] == "b2c_test_invoice_v1" && snapshot["test"] == true && snapshot["not_valid"] == true &&
        positive_id?(snapshot["actor_id"]) && UUID.match?(document.request_key.to_s) &&
        snapshot["request_key"] == document.request_key && snapshot["source_order_id"] == document.b2c_order_id &&
        snapshot["source_shop_id"] == document.shop_id && snapshot["handover_event_id"] == document.b2c_handover_event_id &&
        snapshot["shop_name"].is_a?(String) && document.legal_snapshot == legal_snapshot
      raise BillingDocumentFileArchive::InvalidFile
    end

    confirmation = BillingB2cOrderConfirmation.lock.find_by(id: snapshot["confirmation_id"],
      shop_id: document.shop_id, order_id: document.b2c_order_id)
    unless confirmation && confirmation.sha256 == snapshot["confirmation_sha256"]
      raise BillingDocumentFileArchive::InvalidFile
    end
    confirmation.verified_bytes!
    confirmed = confirmation.snapshot
    unless confirmed.is_a?(Hash) && confirmed.keys.sort ==
        %w[b2c_document_context fee_cents items point slot subtotal_cents total_cents].sort
      raise BillingDocumentFileArchive::InvalidFile
    end
    context = BillingB2cCheckoutContext.normalize!(confirmed["b2c_document_context"])
    unless context.is_a?(Hash) && context["customer_kind"] == "consumer" && context["sale_country"] == "france" &&
        snapshot["customer_kind"] == context["customer_kind"] && snapshot["sale_country"] == context["sale_country"]
      raise BillingDocumentFileArchive::InvalidFile
    end
    fulfillment = archived_fulfillment!(confirmed:, context:)
    unless snapshot["fulfillment"] == fulfillment
      raise BillingDocumentFileArchive::InvalidFile
    end
    declaration = snapshot["pickup_invoice_request"]
    unless declaration.is_a?(Hash) && declaration.keys.sort == %w[actor_id declared_at requested].sort &&
        declaration["actor_id"] == snapshot["actor_id"] && [ true, false ].include?(declaration["requested"]) &&
        valid_declaration_timestamp?(declaration["declared_at"]) &&
        (fulfillment["mode"] == "pickup" ?
          context["invoice_request"] == "requested" || declaration["requested"] :
          !declaration["requested"])
      raise BillingDocumentFileArchive::InvalidFile
    end

    fiscal = document.fiscal_snapshot
    verify_archived_fiscal!(fiscal:, document:, confirmation: confirmed)
    handover = BillingB2cHandoverEvent.lock.find_by(id: document.b2c_handover_event_id,
      shop_id: document.shop_id, order_id: document.b2c_order_id)
    verify_archived_handover!(handover:, fiscal:, document:)
    files = BillingDocumentFile.where(shop_id: document.shop_id, billing_document_id: document.id).to_a
    unless files.size == 1 && files.sole.kind == FILE_KIND
      raise BillingDocumentFileArchive::InvalidFile
    end
    file = BillingDocumentFileArchive.send(:persist!, document:, kind: FILE_KIND, producer: nil)
    verify_file!(document:, file:)
  rescue OrderSubmission::InvalidConfirmation, KeyError, TypeError, ArgumentError => error
    raise BillingDocumentFileArchive::InvalidFile, cause: error
  rescue BillingDocumentFileArchive::IntegrityError, BillingDocumentFileArchive::MissingFile => error
    raise BillingDocumentFileArchive::InvalidFile, cause: error
  end
  private_class_method :verify_archived_document!

  def self.archived_fulfillment!(confirmed:, context:)
    point = confirmed.fetch("point")
    raise BillingDocumentFileArchive::InvalidFile unless point.is_a?(Hash)

    mode = point.fetch("mode")
    destination = context["delivery_destination"]
    case mode
    when "delivery"
      raise BillingDocumentFileArchive::InvalidFile unless destination == "home"
    when "pickup"
      unless destination.nil? || destination == "not_applicable"
        raise BillingDocumentFileArchive::InvalidFile
      end
    else
      raise BillingDocumentFileArchive::InvalidFile
    end
    { "mode" => mode, "delivery_destination" => destination }
  end
  private_class_method :archived_fulfillment!

  def self.verify_archived_fiscal!(fiscal:, document:, confirmation:)
    raise BillingDocumentFileArchive::InvalidFile unless fiscal.is_a?(Hash) &&
      fiscal["source_order_id"] == document.b2c_order_id && fiscal["shop_id"] == document.shop_id &&
      fiscal["currency"] == "EUR"

    confirmed_totals = confirmation.slice("subtotal_cents", "fee_cents", "total_cents")
    unless confirmed_totals.values.all? { |amount| amount.is_a?(Integer) && amount >= 0 } &&
        confirmed_totals["total_cents"] == confirmed_totals["subtotal_cents"] + confirmed_totals["fee_cents"] &&
        fiscal["commercial_totals"] == confirmed_totals &&
        fiscal.dig("totals", "total_cents") == confirmed_totals["total_cents"] &&
        document.amount_cents == confirmed_totals["total_cents"]
      raise BillingDocumentFileArchive::InvalidFile
    end

    confirmed_items = confirmation.fetch("items")
    lines = fiscal.fetch("lines")
    fees = fiscal.fetch("fees")
    raise BillingDocumentFileArchive::InvalidFile unless confirmed_items.is_a?(Array) && confirmed_items.any? &&
      lines.is_a?(Array) && lines.size == confirmed_items.size && fees.is_a?(Array)

    confirmed_by_product = confirmed_items.index_by { |item| item.fetch("product_id") }
    raise BillingDocumentFileArchive::InvalidFile unless confirmed_by_product.size == confirmed_items.size
    lines.each do |line|
      source = confirmed_by_product.fetch(line.dig("item", "product_id"))
      fiscal_item = source.slice("product_id", "quantity", "unit_price_cents", "line_total_cents", "price_basis",
        "tax_rate_percent", "tax_treatment", "tax_legal_reference")
        .merge("id" => line.fetch("source_item_id"), "product_name" => source.fetch("name"),
          "unit_code" => source.fetch("unit_code"),
          "price_rule" => { "fiscal" => source.dig("price_rule", "fiscal") })
      unless line.fetch("item") == fiscal_item && line.fetch("quantity") == source.fetch("quantity") &&
          line.fetch("commercial_cents") == source.fetch("line_total_cents")
        raise BillingDocumentFileArchive::InvalidFile
      end
    end
    unless lines.sum { |line| line.fetch("commercial_cents") } == confirmed_totals["subtotal_cents"] &&
        fees.sum { |fee| fee.fetch("commercial_cents") } == confirmed_totals["fee_cents"]
      raise BillingDocumentFileArchive::InvalidFile
    end

    BillingFiscalCalculation.reconcile_items!(source_id: document.b2c_order_id,
      calculation: fiscal.slice("lines", "fees", "totals"))
  rescue BillingFiscalCalculation::Invalid, FiscalPreparationReconciliation::Invalid,
      FiscalPreparationReconciliation::Mismatch,
      KeyError, TypeError, ArgumentError => error
    raise BillingDocumentFileArchive::InvalidFile, cause: error
  end
  private_class_method :verify_archived_fiscal!

  def self.verify_archived_handover!(handover:, fiscal:, document:)
    unless handover && handover.shop_id == document.shop_id && handover.order_id == document.b2c_order_id &&
        UUID.match?(handover.request_key.to_s) && active_attestation?(handover)
      raise BillingDocumentFileArchive::InvalidFile
    end
    expected_items = fiscal.fetch("lines").map do |line|
      { "order_item_id" => line.fetch("source_item_id"), "quantity" => canonical_decimal(line.fetch("quantity")) }
    end.sort_by { |item| item.fetch("order_item_id") }
    raise BillingDocumentFileArchive::InvalidFile unless expected_items.any? && handover.items == expected_items

    if handover.action == "record"
      raise BillingDocumentFileArchive::InvalidFile unless handover.original_event_id.nil?
    else
      predecessor = BillingB2cHandoverEvent.lock.find_by(id: handover.original_event_id,
        shop_id: document.shop_id, order_id: document.b2c_order_id)
      valid = handover.action == "amend" ? predecessor&.action == "invalidate" : active_attestation?(predecessor)
      raise BillingDocumentFileArchive::InvalidFile unless valid
    end
  rescue Invalid, KeyError, TypeError, ArgumentError => error
    raise BillingDocumentFileArchive::InvalidFile, cause: error
  end
  private_class_method :verify_archived_handover!

  def self.verify_file!(document:, file:)
    raise BillingDocumentFileArchive::InvalidFile unless file.billing_document_id == document.id &&
      file.shop_id == document.shop_id && file.kind == FILE_KIND

    BillingB2cInvoicePdf.verify!(file.verified_bytes!)
  rescue BillingDocumentFileArchive::IntegrityError, BillingDocumentFileArchive::MissingFile => error
    raise BillingDocumentFileArchive::InvalidFile, cause: error
  end
  private_class_method :verify_file!

  def self.document_snapshot(actor:, order:, confirmation:, context:, fulfillment:, handover:, request_key:,
      shop_name:, pickup_invoice_requested:, declared_at:)
    {
      "format" => "b2c_test_invoice_v1",
      "test" => true,
      "not_valid" => true,
      "actor_id" => actor.id,
      "request_key" => request_key,
      "source_order_id" => order.id,
      "source_shop_id" => order.shop_id,
      "confirmation_id" => confirmation.id,
      "confirmation_sha256" => confirmation.sha256,
      "handover_event_id" => handover.id,
      "customer_kind" => context.fetch("customer_kind"),
      "sale_country" => context.fetch("sale_country"),
      "fulfillment" => fulfillment,
      "pickup_invoice_request" => {
        "requested" => pickup_invoice_requested,
        "actor_id" => actor.id,
        "declared_at" => declared_at
      },
      "shop_name" => shop_name
    }
  end
  private_class_method :document_snapshot

  def self.legal_snapshot
    {
      "version" => 1,
      "test" => true,
      "not_valid" => true,
      "customer_quality" => "consumer",
      "sale_country" => "FR"
    }
  end
  private_class_method :legal_snapshot

  def self.canonical_decimal(value)
    BigDecimal(value.to_s).to_s("F")
  rescue ArgumentError, TypeError
    raise Invalid.new(:invalid_decimal_source)
  end
  private_class_method :canonical_decimal

  def self.positive_id?(value)
    value.is_a?(Integer) && value.positive?
  end
  private_class_method :positive_id?

  def self.valid_declaration_timestamp?(value)
    value.is_a?(String) && Time.iso8601(value).iso8601(6) == value
  rescue ArgumentError
    false
  end
  private_class_method :valid_declaration_timestamp?

  def self.require_test_access!
    enabled = Rails.env.test? && ENV["BILLING_ISOLATED_TEST"] == "1" &&
      ENV[FLAG] == "1" && ENV["BILLING_B2C_HANDOVER_TEST"] == "1" &&
      ENV["BILLING_B2C_CHECKOUT_TEST"] == "1" &&
      ENV[BillingB2cFiscalCalculation::FLAG] == "1" && BillingFeature.enabled?
    raise Unavailable, "B2C invoice workflow requires isolated test opt-in" unless enabled

    BillingIsolatedSchemaGuard.verify!
  rescue BillingIsolatedSchemaGuard::Unavailable => error
    raise Unavailable, error.message
  end
  private_class_method :require_test_access!

  def self.require_selected_owner!(user:, shop_id:)
    access = Current.shop_access
    unless user.active? && user.seller? && access&.owner? && access.user.id == user.id &&
        access.shop.id == shop_id
      raise Pundit::NotAuthorizedError
    end
  end
  private_class_method :require_selected_owner!

  def self.with_selected_owner!(actor:)
    tenant_id = ActsAsTenant.current_tenant&.id
    caller_session = Current.session
    unless positive_id?(tenant_id) && caller_session&.user_id == actor.id &&
        caller_session.selected_shop_id == tenant_id
      raise Pundit::NotAuthorizedError
    end
    session_snapshot = [ caller_session.id, caller_session.selected_shop_id, caller_session.shop_context_version ]

    ApplicationRecord.transaction(requires_new: true) do
      user = User.lock("FOR NO KEY UPDATE").find_by(id: actor.id)
      session = Session.lock.find_by(id: session_snapshot.first, user_id: actor.id)
      unless user&.active? && session && !session.restricted? &&
          [ session.id, session.selected_shop_id, session.shop_context_version ] == session_snapshot &&
          session.selected_shop_id == tenant_id && BillingB2cHandoverAccess.send(:valid_age?, user, session)
        raise Pundit::NotAuthorizedError
      end
      ShopSelection.verify_locked_context!(session)
      shop = Shop.lock.find_by(id: tenant_id)
      raise Pundit::NotAuthorizedError unless shop && shop.closed_at.nil?

      ShopStaffMembership.where(shop_id: shop.id, user_id: user.id).order(:id).lock.load
      memberships = ShopStaffMembership.where(shop_id: shop.id, user_id: user.id).select(:id)
      ShopStaffPermission.where(shop_id: shop.id, shop_staff_membership_id: memberships).order(:id).lock.load
      access = ShopAccess.for(user:, shop:)
      Current.set(session:, shop_access: access) do
        require_selected_owner!(user:, shop_id: shop.id)
        yield user, shop
      end
    end
  end
  private_class_method :with_selected_owner!

  def self.require_database_guards!
    BillingWorkflow.send(:require_database_guards!)
    installed = ActiveRecord::Base.connection.select_rows(<<~SQL)
      SELECT c.relname, t.tgname, p.proname, t.tgtype, t.tgenabled
      FROM pg_catalog.pg_trigger t
      JOIN pg_catalog.pg_class c ON c.oid = t.tgrelid
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
      JOIN pg_catalog.pg_proc p ON p.oid = t.tgfoid
      WHERE NOT t.tgisinternal AND n.nspname = 'public' AND p.pronamespace = n.oid
        AND t.tgqual IS NULL AND t.tgnargs = 0 AND p.pronargs = 0
        AND ((c.relname = 'billing_document_files' AND t.tgname = 'billing_document_files_immutable'
              AND p.proname = 'prevent_billing_record_mutation' AND t.tgtype = 27 AND t.tgenabled IN ('O', 'A'))
          OR (c.relname = 'billing_b2c_order_confirmations'
              AND t.tgname = 'billing_b2c_order_confirmations_immutable'
              AND p.proname = 'prevent_billing_record_mutation' AND t.tgtype = 27 AND t.tgenabled IN ('O', 'A'))
          OR (c.relname = 'billing_b2c_handover_events' AND t.tgname = 'b2c_handover_append'
              AND p.proname = 'guard_b2c_handover_event' AND t.tgtype = 31 AND t.tgenabled = 'A')
          OR (c.relname = 'billing_b2c_handover_events' AND t.tgname = 'b2c_handover_no_truncate'
              AND p.proname = 'guard_b2c_handover_event' AND t.tgtype = 34 AND t.tgenabled = 'A'))
    SQL
    expected = %w[
      billing_document_files_immutable
      billing_b2c_order_confirmations_immutable
      b2c_handover_append
      b2c_handover_no_truncate
    ]
    raise BillingWorkflow::SchemaUnavailable unless (installed.map { |row| row[1] } & expected).sort == expected.sort
  rescue BillingWorkflow::SchemaUnavailable, ActiveRecord::StatementInvalid => error
    raise Unavailable, "Required billing immutability controls are unavailable", cause: error
  end
  private_class_method :require_database_guards!
end
