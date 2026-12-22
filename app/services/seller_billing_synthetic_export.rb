require "json"
require "tempfile"
require Rails.root.join("lib/billing_isolated_schema_guard")

class SellerBillingSyntheticExport
  class Unavailable < StandardError; end
  class Invalid < StandardError; end

  MAX_DAYS = 90
  MAX_DOCUMENTS = 5_000
  FLAG = "BILLING_SYNTHETIC_EXPORT_TEST"

  def self.require_enabled!
    raise Unavailable unless Rails.env.test? && ENV[FLAG] == "1" && BillingFeature.enabled?

    BillingIsolatedSchemaGuard.verify!
  rescue BillingIsolatedSchemaGuard::Unavailable => error
    raise Unavailable, error.message
  end

  def self.generate!(shop:, actor:, from:, to:)
    require_enabled!
    first, last = dates!(from, to)
    SellerExportContext.with(shop:, actor:, enabled: true, policy: SellerBillingSyntheticExportPolicy) do
      require_enabled!
      scope = BillingDocumentPolicy::Scope.new(actor, BillingDocument).resolve.where(shop_id: shop.id)
      shop_documents = BillingDocument.where(shop_id: shop.id)
      raise Invalid, "Date de document absente" if shop_documents.where(issued_on: nil).exists?

      ids = shop_documents.where(issued_on: first..last).order(:id).limit(MAX_DOCUMENTS + 1).pluck(:id)
      raise Invalid, "Trop de documents" if ids.size > MAX_DOCUMENTS

      documents = scope.where(id: ids).order(:id).lock.preload(
        :invoice_draft, :invoice_draft_version, :billing_document_deliveries,
        :billing_invoice_lines, :billing_invoice_fees, :billing_credit_lines, :billing_credit_fees, delivery_notes: :order
      ).to_a
      raise Invalid, "Sources indisponibles" unless documents.map(&:id) == ids

      credits = documents.select { |document| document.kind == "credit" }
      originals = original_invoices!(credits, scope)
      selected_invoices = documents.select { |document| document.kind == "invoice" }
      invoices = (selected_invoices + originals.values).uniq(&:id)
      invoices.each { |invoice| document_data!(invoice) unless selected_invoices.any? { |selected| selected.id == invoice.id } }
      records = documents.map { |document| document_data!(document, original: originals[document.original_invoice_id]) }
      verify_confirmations!(invoices) if invoices.any?
      payload = JSON.generate({ test_only: true, not_accounting_format: true, documents: records })
      Tempfile.create([ "billing-export-test-", ".json" ]) do |file|
        file.binmode
        file.write(payload)
        file.flush
        file.rewind
        yield file.read
      end
    end
  end

  def self.dates!(from, to)
    unless [ from, to ].all? { |value| value.is_a?(String) && value.match?(/\A\d{4}-\d{2}-\d{2}\z/) }
      raise Invalid, "Période invalide"
    end
    first = Date.iso8601(from)
    last = Date.iso8601(to)
    raise Invalid, "Période invalide" if last < first || (last - first).to_i >= MAX_DAYS

    [ first, last ]
  rescue Date::Error
    raise Invalid, "Période invalide"
  end
  private_class_method :dates!

  def self.original_invoices!(credits, scope)
    return {} if credits.empty?

    original_ids = credits.map(&:original_invoice_id)
    raise Invalid, "Facture d'origine indisponible" unless original_ids.all? { |id| id.is_a?(Integer) && id.positive? }

    invoices = scope.where(kind: "invoice", id: original_ids.uniq).order(:id).lock.preload(
      :invoice_draft, :invoice_draft_version, :billing_document_deliveries,
      :billing_invoice_lines, :billing_invoice_fees, delivery_notes: :order
    ).to_a
    raise Invalid, "Facture d'origine indisponible" unless invoices.map(&:id) == original_ids.uniq.sort

    siblings = BillingDocument.where(shop_id: invoices.first.shop_id, kind: "credit", original_invoice_id: original_ids)
      .pluck(:original_invoice_id, :id).group_by(&:first)
    unless credits.all? { |credit| siblings.fetch(credit.original_invoice_id, []).map(&:last) == [ credit.id ] }
      raise Invalid, "Avoirs concurrents non vérifiables"
    end
    invoices.index_by(&:id)
  end
  private_class_method :original_invoices!

  def self.document_data!(document, original: nil)
    unless document.issued_on && document.snapshot.is_a?(Hash) && document.snapshot.present? &&
        document.issuer_snapshot.is_a?(Hash) && document.issuer_snapshot.present? &&
        document.legal_snapshot.is_a?(Hash) && document.legal_snapshot["version"].is_a?(Integer) &&
        (1..5).cover?(document.legal_snapshot["version"]) &&
        document.fiscal_snapshot.is_a?(Hash)
      raise Invalid, "Instantané incomplet"
    end
    case document.kind
    when "invoice" then verify_invoice_sources!(document)
    when "credit" then verify_credit_sources!(document, original)
    else raise Invalid, "Provenance du document indisponible"
    end
    totals = document.fiscal_snapshot["totals"]
    raise Invalid, "Totaux absents" unless totals.is_a?(Hash)

    amounts = %w[base_cents tax_cents total_cents]
    rates = totals["rates"]
    unless rates.is_a?(Array) && rates.any? && amounts.all? { |key| totals[key].is_a?(Integer) && totals[key] >= 0 } &&
        totals["base_cents"] + totals["tax_cents"] == totals["total_cents"]
      raise Invalid, "Totaux invalides"
    end
    rows = rates.map do |rate|
      unless rate.is_a?(Hash) && rate["tax_rate_percent"].is_a?(String) &&
          rate["tax_rate_percent"].match?(/\A\d+(?:\.\d+)?\z/) &&
          amounts.all? { |key| rate[key].is_a?(Integer) && rate[key] >= 0 } &&
          rate["base_cents"] + rate["tax_cents"] == rate["total_cents"]
        raise Invalid, "Ventilation invalide"
      end
      rate.slice("tax_rate_percent", *amounts)
    end
    raise Invalid, "Ventilation incohérente" unless amounts.all? { |key| rows.sum { |row| row.fetch(key) } == totals[key] }

    { id: document.id, kind: document.kind, number: document.number, issued_on: document.issued_on.iso8601,
      original_invoice_id: document.original_invoice_id, stored_amount_cents: document.amount_cents,
      totals: totals.slice(*amounts).merge("rates" => rows) }
  end
  private_class_method :document_data!

  def self.verify_invoice_sources!(document)
    raise Invalid, "Provenance du document indisponible" unless document.kind == "invoice"

    draft = document.invoice_draft
    version = document.invoice_draft_version
    unless draft && version && draft.id == document.invoice_draft_id && draft.shop_id == document.shop_id &&
        draft.professional_customer_id && version.id == document.invoice_draft_version_id &&
        version.shop_id == document.shop_id && version.invoice_draft_id == draft.id &&
        version.redacted_at.nil? && version.snapshot == document.snapshot
      raise Invalid, "Préparation indisponible"
    end

    deliveries = document.snapshot.fetch("deliveries")
    unless deliveries.is_a?(Array) && deliveries.any? && deliveries.all? { |delivery| delivery.is_a?(Hash) }
      raise Invalid, "Livraisons indisponibles"
    end
    ids = deliveries.map { |delivery| delivery.fetch("note_id") }
    notes = document.delivery_notes.to_a
    linked_ids = document.billing_document_deliveries.map(&:delivery_note_id)
    unless ids.uniq.size == ids.size && ids.sort == linked_ids.sort && ids.sort == notes.map(&:id).sort &&
        notes.all? { |note| note.shop_id == document.shop_id && note.professional_customer_id == draft.professional_customer_id &&
          note.anonymized_at.nil? && note.order&.shop_id == document.shop_id }
      raise Invalid, "Livraisons incohérentes"
    end
    notes_by_id = notes.index_by(&:id)
    version_number = document.legal_snapshot.fetch("version")
    unless deliveries.all? do |delivery|
      note = notes_by_id.fetch(delivery.fetch("note_id"))
      delivery.fetch("content") == note.snapshot &&
        (version_number == 5 || delivery.fetch("delivered_at") == note.delivered_at.iso8601(6))
    end
      raise Invalid, "Livraisons incohérentes"
    end
    verify_v5_deliveries!(document, notes, deliveries) if version_number == 5

    fiscal = document.fiscal_snapshot
    fees = fiscal.fetch("fees")
    raise Invalid, "Frais indisponibles" unless fees.is_a?(Array) && fees.all? { |fee| fee.is_a?(Hash) }

    qualifications = fees.filter_map do |fee|
      next unless fee["qualification_origin"] == "explicit"

      { delivery_note_id: fee.fetch("source_note_id"), tax_rate_percent: fee.fetch("tax_rate_percent"),
        tax_treatment: fee.fetch("tax_treatment"), tax_legal_reference: fee["tax_legal_reference"],
        evidence_reference: fee.fetch("evidence_reference") }
    end
    calculated = BillingFiscalCalculation.invoice!(document.snapshot, fee_qualifications: qualifications)
    raise Invalid, "Calcul fiscal incohérent" unless calculated == fiscal
    raise Invalid, "Montant commercial incohérent" unless document.amount_cents == document.snapshot.fetch("total_cents")

    verify_invoice_rows!(document, calculated)
  rescue BillingFiscalCalculation::Invalid => error
    message = error.code == :mixed_commercial_bases ? "Bases mixtes non vérifiables" : "Calcul fiscal non vérifiable"
    raise Invalid, message, cause: error
  rescue KeyError, TypeError, ArgumentError, FiscalTtcConversion::Unreconstructible,
      FiscalPreparationReconciliation::Mismatch => error
    raise Invalid, "Sources fiscales non vérifiables", cause: error
  end
  private_class_method :verify_invoice_sources!

  def self.verify_v5_deliveries!(document, notes, deliveries)
    BillingWorkflow.send(:verify_delivery_proofs!, notes:, deliveries:)
    legal = document.legal_snapshot
    operation = legal.fetch("operation")
    raise Invalid, "Opération indisponible" unless operation.is_a?(Hash)

    legal_deliveries = operation.fetch("deliveries")
    unless legal_deliveries.is_a?(Array) && legal_deliveries.all? { |entry| entry.is_a?(Hash) } &&
        legal_deliveries.map { |entry| [ entry.fetch("note_id"), entry.fetch("delivered_at") ] }.sort ==
          deliveries.map { |entry| [ entry.fetch("note_id"), entry.fetch("delivered_at") ] }.sort
      raise Invalid, "Dates de remise incohérentes"
    end

    payment = legal.fetch("payment")
    raise Invalid, "Paiement indisponible" unless payment.is_a?(Hash)

    fresh = payment.fetch("fresh_produce")
    raise Invalid, "Échéances indisponibles" unless fresh.is_a?(Hash)

    deadlines = fresh.fetch("deadlines")
    notice = fresh.fetch("accounting_notice")
    approval = fresh.fetch("late_approval")
    unless deadlines.is_a?(Array) && deadlines.all? { |deadline| deadline.is_a?(Hash) } &&
        notice.is_a?(Hash) && (approval.nil? || approval.is_a?(Hash))
      raise Invalid, "Échéances indisponibles"
    end
    entries = deadlines.map do |deadline|
      delivery = deliveries.find { |entry| entry.fetch("note_id") == deadline.fetch("note_id") }
      raise Invalid, "Échéances incohérentes" unless delivery

      time = Time.iso8601(delivery.fetch("delivered_at"))
      due_on = deadline.fetch("contract_due_on")
      { note_id: deadline.fetch("note_id"), actual_at: time.getutc, actual_offset_seconds: time.utc_offset,
        location: { zone: deadline.fetch("delivery_zone"), territory: deadline.fetch("delivery_territory"),
          confirmed: true, reference: deadline.fetch("location_reference") },
        eligibility: { confirmed: true, reference: deadline.fetch("eligibility_reference") },
        contract: { kind: deadline.fetch("contract_kind"), due_on: due_on.nil? ? nil : Date.iso8601(due_on),
          confirmed: true, reference: deadline.fetch("contract_reference") } }
    end
    result = BillingB2bFreshProducePayment.call(deliveries: entries, issued_at: Time.iso8601(fresh.fetch("issued_at")),
      fiscal_year: { starts_on: Date.iso8601(notice.fetch("fiscal_year_start_on")), confirmed: true,
        reference: notice.fetch("fiscal_year_reference") },
      late_approval: approval.nil? ? nil : { confirmed: true, reason: approval.fetch("reason") },
      actor_id: legal.fetch("confirmed_by_id"))
    calculated = BillingLegalSnapshot.send(:fresh_payment!, result, deliveries:)
    payment_deadlines = payment.fetch("deadlines")
    unless calculated == fresh && result.issued_on == document.issued_on && payment.fetch("due_on") == fresh.fetch("due_on") &&
        payment_deadlines.is_a?(Array) && payment_deadlines.all? { |entry| entry.is_a?(Hash) } &&
        payment_deadlines.map { |entry| [ entry.fetch("note_id"), entry.fetch("latest_due_on") ] }.sort ==
          deadlines.map { |entry| [ entry.fetch("note_id"), entry.fetch("initial_due_on") ] }.sort
      raise Invalid, "Échéances incohérentes"
    end
  rescue BillingWorkflow::Invalid, BillingB2bFreshProducePayment::Invalid, KeyError, TypeError, ArgumentError => error
    raise Invalid, "Preuve ou échéances non vérifiables", cause: error
  end
  private_class_method :verify_v5_deliveries!

  def self.verify_credit_sources!(credit, invoice)
    unless invoice && invoice.kind == "invoice" && credit.original_invoice_id == invoice.id &&
        credit.original_kind == "invoice" && credit.shop_id == invoice.shop_id &&
        credit.billing_issuer_id == invoice.billing_issuer_id && credit.issuer_snapshot == invoice.issuer_snapshot &&
        credit.issued_on >= invoice.issued_on && credit.snapshot == credit.fiscal_snapshot
      raise Invalid, "Facture d'origine incohérente"
    end
    verify_credit_identity!(credit, invoice)
    original_lines = invoice.billing_invoice_lines.to_a
    original_fees = invoice.billing_invoice_fees.to_a
    lines = credit.billing_credit_lines.to_a
    fees = credit.billing_credit_fees.to_a
    unless original_lines.any? && lines.map(&:billing_invoice_line_id).sort == original_lines.map(&:id).sort &&
        fees.map(&:billing_invoice_fee_id).sort == original_fees.map(&:id).sort &&
        (lines + fees).all? { |row| row.shop_id == credit.shop_id && row.original_invoice_id == invoice.id }
      raise Invalid, "Avoir partiel ou incomplet"
    end

    original_lines_by_id = original_lines.index_by(&:id)
    original_fees_by_id = original_fees.index_by(&:id)
    unless lines.all? do |row|
      source = original_lines_by_id.fetch(row.billing_invoice_line_id)
      row.quantity == source.quantity && row.base_cents == source.base_cents && row.commercial_cents == source.commercial_cents
    end
      raise Invalid, "Avoir partiel ou incohérent"
    end
    unless fees.all? do |row|
      source = original_fees_by_id.fetch(row.billing_invoice_fee_id)
      row.base_cents == source.base_cents && row.commercial_cents == source.commercial_cents
    end
      raise Invalid, "Frais d'avoir incomplets"
    end

    totals = invoice.fiscal_snapshot.fetch("totals")
    calculated = BillingFiscalCalculation.credit!(
      originals: original_lines.map { |row| row.data.merge("original_line_id" => row.id) },
      lines: lines.map { |row| { original_line_id: row.billing_invoice_line_id, quantity: row.quantity.to_s("F") } },
      original_fees: original_fees.map { |row| row.data.merge("original_fee_id" => row.id) },
      fees: fees.map { |row| { original_fee_id: row.billing_invoice_fee_id, commercial_cents: row.commercial_cents } },
      expected: totals.slice("base_cents", "tax_cents", "total_cents").symbolize_keys
    )
    remaining = BillingWorkflow.send(:after_reduction!, invoice: invoice, credits: [], fiscal: calculated)
    unless credit.fiscal_snapshot.except("after_reduction") == calculated &&
        calculated.fetch("totals") == totals &&
        credit.fiscal_snapshot["after_reduction"] == remaining &&
        remaining.fetch("rates").all? { |rate| rate["base_cents"] == 0 && rate["tax_cents"] == 0 } &&
        credit.amount_cents == invoice.amount_cents &&
        credit.amount_cents == (lines + fees).sum(&:commercial_cents)
      raise Invalid, "Totaux d'avoir incohérents"
    end
    verify_credit_rows!(lines, fees, calculated)
  rescue BillingFiscalCalculation::Invalid, BillingWorkflow::Invalid, FiscalTtcConversion::Unreconstructible,
      FiscalPreparationReconciliation::Mismatch, KeyError, TypeError, ArgumentError => error
    raise Invalid, "Sources d'avoir non vérifiables", cause: error
  end
  private_class_method :verify_credit_sources!

  def self.verify_credit_identity!(credit, invoice)
    source = invoice.legal_snapshot
    legal = credit.legal_snapshot
    unless source.is_a?(Hash) && [ 4, 5 ].include?(source["version"]) &&
        legal.is_a?(Hash) && legal["version"] == source["version"] &&
        %w[original_invoice next_invoice refund].include?(legal["credit_intention"]) &&
        legal["confirmed_by_id"].is_a?(Integer) && legal["confirmed_by_id"].positive? &&
        legal["confirmed_at"].is_a?(String) &&
        legal.except("confirmed_by_id", "confirmed_at", "credit_intention") ==
          source.except("confirmed_by_id", "confirmed_at")
      raise Invalid, "Identité d'avoir non vérifiable"
    end
    Time.iso8601(legal.fetch("confirmed_at"))
    identity = legal.fetch("customer")
    issuer = legal.fetch("issuer")
    raise Invalid, "Identité d'avoir non vérifiable" unless identity.is_a?(Hash) && issuer.is_a?(Hash)

    customer = ProfessionalCustomer.lock.find_by(id: invoice.invoice_draft.professional_customer_id, shop_id: invoice.shop_id)
    confirmer = User.find_by(id: legal["confirmed_by_id"])
    address = customer&.professional_addresses&.lock&.find_by(id: identity.fetch("billing_address_id"),
      shop_id: invoice.shop_id, purpose: "billing", archived_at: nil)
    unless customer && confirmer && customer.shop_id == invoice.shop_id && customer.name == identity.fetch("name") &&
        address && address.address == identity.fetch("billing_address")
      raise Invalid, "Identité d'avoir non vérifiable"
    end
    BillingLegalSnapshot.credit!(confirmation: { issuer: issuer.deep_symbolize_keys,
      customer: identity.except("billing_address").deep_symbolize_keys }, invoice: invoice,
      issuer: invoice.issuer_snapshot, customer: customer, actor: confirmer,
      credit_intention: legal.fetch("credit_intention"), snapshot_version: source.fetch("version"))
  end
  private_class_method :verify_credit_identity!

  def self.verify_credit_rows!(lines, fees, calculated)
    indexed_lines = calculated.fetch("lines").index_by { |line| line.fetch("original_line_id") }
    indexed_fees = calculated.fetch("fees").index_by { |fee| fee.fetch("original_fee_id") }
    unless indexed_lines.size == lines.size && lines.all? { |row| row.data == indexed_lines[row.billing_invoice_line_id] } &&
        indexed_fees.size == fees.size && fees.all? { |row| row.data == indexed_fees[row.billing_invoice_fee_id] }
      raise Invalid, "Lignes d'avoir incohérentes"
    end
  end
  private_class_method :verify_credit_rows!

  def self.verify_confirmations!(documents)
    notes = documents.flat_map { |document| document.delivery_notes.to_a }
    orders = notes.map(&:order)
    ids = orders.map(&:id)
    events = OrderEvent.where(order_id: ids, action: %w[submit accept_price_change])
      .where("jsonb_exists(operation, ?)", "fiscal_confirmation").pluck(:order_id).uniq
    unless orders.all? { |order| order.summary.is_a?(Hash) && order.summary["fiscal_confirmation"].is_a?(Hash) } &&
        events.sort == ids.uniq.sort
      raise Invalid, "Confirmation fiscale indisponible"
    end
    fiscal = {
      "sources" => documents.flat_map { |document| document.fiscal_snapshot.fetch("sources") },
      "fees" => documents.flat_map { |document| document.fiscal_snapshot.fetch("fees") }
    }
    BillingWorkflow.send(:verify_accepted_confirmations!, notes: notes, fiscal: fiscal)
  rescue BillingWorkflow::Invalid, KeyError, TypeError, ArgumentError => error
    raise Invalid, "Confirmation fiscale incohérente", cause: error
  end
  private_class_method :verify_confirmations!

  def self.verify_invoice_rows!(document, fiscal)
    lines = fiscal.fetch("lines")
    fees = fiscal.fetch("fees")
    raise Invalid, "Lignes indisponibles" unless lines.is_a?(Array) && lines.all? { |line| line.is_a?(Hash) }

    indexed_lines = lines.index_by { |line| [ line.fetch("source_note_id"), line.fetch("source_item_id") ] }
    stored_lines = document.billing_invoice_lines.to_a
    unless indexed_lines.size == lines.size && stored_lines.size == lines.size && stored_lines.all? do |row|
      line = indexed_lines[[ row.delivery_note_id, row.source_item_id ]]
      line && row.shop_id == document.shop_id && row.data == line &&
        row.quantity == BigDecimal(line.fetch("quantity")) &&
        row.base_cents == line.fetch("base_cents") && row.commercial_cents == line.fetch("commercial_cents")
    end
      raise Invalid, "Lignes incohérentes"
    end
    indexed_fees = fees.index_by { |fee| [ fee.fetch("source_note_id"), fee.fetch("allocation_key") ] }
    stored_fees = document.billing_invoice_fees.to_a
    unless indexed_fees.size == fees.size && stored_fees.size == fees.size && stored_fees.all? do |row|
      fee = indexed_fees[[ row.delivery_note_id, row.allocation_key ]]
      fee && row.shop_id == document.shop_id && row.data == fee &&
        row.base_cents == fee.fetch("base_cents") && row.commercial_cents == fee.fetch("commercial_cents")
    end
      raise Invalid, "Frais incohérents"
    end
  end
  private_class_method :verify_invoice_rows!
end
