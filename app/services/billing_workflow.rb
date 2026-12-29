require "time"

class BillingWorkflow
  class FeatureDisabled < StandardError; end
  class SchemaUnavailable < StandardError; end
  class Invalid < StandardError
    attr_reader :code

    def initialize(code)
      @code = code
      super(code.to_s)
    end
  end

  def self.issue!(actor:, draft_id:, version_id:, request_key:, fee_qualifications: [], legal_details: nil)
    require_feature!
    with_synthetic_original! do
      issue_document!(actor:, draft_id:, version_id:, request_key:, fee_qualifications:, legal_details:)
    end
  end

  def self.credit!(actor:, invoice_id:, lines:, expected:, request_key:, fees: [], identity_confirmation: nil,
      credit_intention: nil, declarations: nil)
    require_feature!
    with_synthetic_original! do
      credit_document!(actor:, invoice_id:, lines:, expected:, request_key:, fees:, identity_confirmation:,
        credit_intention:, declarations:)
    end
  end

  def self.with_synthetic_original!(&create_document)
    BillingPgFileLab.send(:persist_synthetic_original!, &create_document).document
  rescue BillingPgFileLab::Unavailable
    require_feature!
    raise
  end
  private_class_method :with_synthetic_original!

  def self.issue_document!(actor:, draft_id:, version_id:, request_key:, fee_qualifications: [], legal_details: nil,
      review_check: nil, replay_only: false)
    require_feature!
    validate_key!(request_key)
    InvoiceDraftWorkflow.send(:with_seller, actor) do |user, shop|
      require_feature!
      require_locked_session!
      require_database_guards!
      draft = InvoiceDraft.lock.find(draft_id)
      raise Pundit::NotAuthorizedError unless BillingDocumentPolicy.new(user, draft).issue?
      raise Invalid.new(:draft_unavailable) unless draft.generated? && draft.professional_customer_id

      customer = InvoiceDraftAccessLock.lock_customer!(shop_id: shop.id, customer_id: draft.professional_customer_id, user_id: user.id)
      version = draft.invoice_draft_versions.order(number: :desc).lock.first
      raise Invalid.new(:stale_version) unless version && version.id == version_id && version.redacted_at.nil?

      existing = BillingDocument.find_by(request_key:)
      raise Invalid.new(:review_required) if replay_only && !existing

      ids = draft.invoice_draft_deliveries.where(released_at: nil).order(:delivery_note_id).pluck(:delivery_note_id)
      notes = authorized_notes!(user:, ids:, customer_id: draft.professional_customer_id)
      deliveries = version.snapshot.fetch("deliveries")
      raise Invalid.new(:source_mismatch) unless deliveries.is_a?(Array) && deliveries.all? { |delivery| delivery.is_a?(Hash) }
      raise Invalid.new(:source_mismatch) unless deliveries.map { |delivery| delivery.fetch("note_id") }.sort == ids

      by_id = notes.index_by(&:id)
      raise Invalid.new(:source_mismatch) unless deliveries.all? do |delivery|
        delivery.fetch("content") == by_id.fetch(delivery.fetch("note_id")).snapshot
      end
      fiscal = BillingFiscalCalculation.invoice!(version.snapshot, fee_qualifications:)
      verify_accepted_confirmations!(notes:, fiscal:)
      issuer = issuer_for!(shop)
      snapshot_version = existing&.legal_snapshot&.dig("version") || 5
      fresh_payment = nil
      if snapshot_version == 5
        issued_at = if existing
          Time.iso8601(existing.legal_snapshot.fetch("payment").fetch("fresh_produce").fetch("issued_at"))
        else
          verify_delivery_proofs!(notes:, deliveries:)
          Time.current.to_time
        end
        fresh_payment = fresh_produce_payment!(details: legal_details, deliveries:, issued_at:, actor_id: user.id)
        legal_details = legal_details.except(:fresh_produce)
      end
      legal = BillingLegalSnapshot.invoice!(details: legal_details, issuer: issuer.fetch(:snapshot),
        customer:, deliveries:, actor: user, fiscal:, snapshot_version:, fresh_payment:)
      review_check&.call(version:, deliveries:, customer:, issuer:, fiscal:, legal:, notes:)
      if existing
        raise Invalid.new(:request_mismatch) unless existing.kind == "invoice" && existing.invoice_draft_id == draft.id &&
          existing.invoice_draft_version_id == version.id && existing.fiscal_snapshot == fiscal && existing.legal_snapshot.is_a?(Hash) &&
          existing.legal_snapshot.except("confirmed_at") == legal.except("confirmed_at")
        next existing
      end
      raise Invalid.new(:invoice_exists) if BillingDocument.where(kind: "invoice", invoice_draft_id: draft.id).exists?
      raise Invalid.new(:delivery_already_billed) if BillingDocumentDelivery.where(delivery_note_id: ids).exists?

      amount = version.snapshot.fetch("total_cents")
      raise Invalid.new(:invalid_amount) unless amount.is_a?(Integer) && amount.positive?

      BillingB2bSyntheticIssuance.verify_access!
      raise Invalid.new(:issuance_date_changed) if fresh_payment &&
        fresh_payment.issued_on != Time.current.in_time_zone("Paris").to_date
      number = take_number_for_verified_deliveries!(issuer_id: issuer.fetch(:id), notes:, deliveries:)
      raise Invalid.new(:issuance_date_changed) if fresh_payment &&
        fresh_payment.issued_on != Time.current.in_time_zone("Paris").to_date
      document = BillingDocument.create!(shop:, billing_issuer_id: issuer.fetch(:id), kind: "invoice", invoice_draft: draft,
        invoice_draft_version: version, request_key:, number:, amount_cents: amount,
        issued_on: fresh_payment ? fresh_payment.issued_on : Time.current.in_time_zone("Paris").to_date,
        snapshot: version.snapshot, fiscal_snapshot: fiscal,
        issuer_snapshot: issuer.fetch(:snapshot), legal_snapshot: legal)
      notes.each do |note|
        BillingDocumentDelivery.create!(shop:, billing_document: document, delivery_note: note)
        BillingB2bSyntheticIssuance.record!(document:, note:)
      end
      fiscal.fetch("lines").each do |line|
        BillingInvoiceLine.create!(shop:, billing_document: document, delivery_note_id: line.fetch("source_note_id"),
          source_item_id: line.fetch("source_item_id"), quantity: line.fetch("quantity"),
          base_cents: line.fetch("base_cents"), commercial_cents: line.fetch("commercial_cents"), data: line)
      end
      fiscal.fetch("fees").each do |fee|
        BillingInvoiceFee.create!(shop:, billing_document: document, delivery_note_id: fee.fetch("source_note_id"),
          actor: user, allocation_key: fee.fetch("allocation_key"), base_cents: fee.fetch("base_cents"),
          commercial_cents: fee.fetch("commercial_cents"), data: fee)
      end
      document
    end
  rescue KeyError => error
    raise Invalid.new(:source_mismatch), cause: error
  rescue BillingFiscalCalculation::Invalid => error
    raise Invalid.new(error.code), cause: error
  rescue FiscalTtcConversion::Unreconstructible => error
    raise Invalid.new(:unreconstructible_ttc), cause: error
  rescue FiscalPreparationReconciliation::Mismatch => error
    raise Invalid.new(:fiscal_reconciliation_mismatch), cause: error
  rescue ActiveRecord::RecordNotUnique => error
    translate_conflict!(error)
  end
  private_class_method :issue_document!

  def self.credit_document!(actor:, invoice_id:, lines:, expected:, request_key:, fees: [], identity_confirmation: nil,
      credit_intention: nil, declarations: nil)
    require_feature!
    validate_key!(request_key)
    InvoiceDraftWorkflow.send(:with_seller, actor) do |user, shop|
      require_feature!
      require_locked_session!
      require_database_guards!
      invoice = BillingDocument.lock.find_by!(id: invoice_id, kind: "invoice")
      raise Pundit::NotAuthorizedError unless BillingDocumentPolicy.new(user, invoice).credit?

      ids = invoice.billing_document_deliveries.order(:delivery_note_id).pluck(:delivery_note_id)
      customers = DeliveryNote.where(id: ids).distinct.pluck(:professional_customer_id)
      raise Pundit::NotAuthorizedError unless customers.one? && customers.first

      customer = InvoiceDraftAccessLock.lock_customer!(shop_id: shop.id, customer_id: customers.first, user_id: user.id)
      authorized_notes!(user:, ids:, customer_id: customers.first)
      original_lines = invoice.billing_invoice_lines.order(:id).to_a
      originals = original_lines.map { |line| line.data.merge("original_line_id" => line.id) }
      original_fees = invoice.billing_invoice_fees.order(:id).to_a
      fee_sources = original_fees.map { |fee| fee.data.merge("original_fee_id" => fee.id) }
      fiscal = BillingFiscalCalculation.credit!(originals:, lines:, expected:, original_fees: fee_sources, fees:)
      issuer = issuer_for!(shop, expected_id: invoice.billing_issuer_id)
      existing = BillingDocument.find_by(request_key:)
      snapshot_version = credit_snapshot_version(invoice:, existing:)
      legal = BillingLegalSnapshot.credit!(confirmation: identity_confirmation, invoice:,
        issuer: issuer.fetch(:snapshot), customer:, actor: user, credit_intention:, declarations:, snapshot_version:)
      if existing
        raise Invalid.new(:request_mismatch) unless existing.kind == "credit" &&
          existing.original_invoice_id == invoice.id &&
          existing.fiscal_snapshot.except("after_reduction") == fiscal && existing.legal_snapshot.is_a?(Hash) &&
          existing.legal_snapshot.except("confirmed_at") == legal.except("confirmed_at")
        next existing
      end
      amount = (fiscal.fetch("lines") + fiscal.fetch("fees")).sum { |line| line.fetch("commercial_cents") }
      raise Invalid.new(:invalid_amount) unless amount.positive?

      credits = invoice.credits.to_a
      require_total_credit!(invoice:, original_lines:, original_fees:, fiscal:, credits:)
      check_credit_budgets!(invoice:, original_lines:, original_fees:, fiscal:, amount:, credits:)
      fiscal["after_reduction"] = after_reduction!(invoice:, credits:, fiscal:)
      document = BillingDocument.create!(shop:, billing_issuer_id: issuer.fetch(:id), kind: "credit", original_invoice: invoice,
        original_kind: "invoice", request_key:, number: take_number!(issuer.fetch(:id)), amount_cents: amount,
        issued_on: Time.current.in_time_zone("Paris").to_date,
        snapshot: fiscal, fiscal_snapshot: fiscal, issuer_snapshot: invoice.issuer_snapshot, legal_snapshot: legal)
      fiscal.fetch("lines").each do |line|
        BillingCreditLine.create!(shop:, billing_document: document, original_invoice: invoice,
          billing_invoice_line_id: line.fetch("original_line_id"), quantity: line.fetch("quantity"),
          base_cents: line.fetch("base_cents"), commercial_cents: line.fetch("commercial_cents"), data: line)
      end
      fiscal.fetch("fees").each do |fee|
        BillingCreditFee.create!(shop:, billing_document: document, original_invoice: invoice,
          billing_invoice_fee_id: fee.fetch("original_fee_id"), base_cents: fee.fetch("base_cents"),
          commercial_cents: fee.fetch("commercial_cents"), data: fee)
      end
      document
    end
  rescue BillingFiscalCalculation::Invalid => error
    raise Invalid.new(error.code), cause: error
  rescue FiscalTtcConversion::Unreconstructible => error
    raise Invalid.new(:unreconstructible_ttc), cause: error
  rescue FiscalPreparationReconciliation::Mismatch => error
    raise Invalid.new(:fiscal_reconciliation_mismatch), cause: error
  rescue ActiveRecord::RecordNotUnique => error
    translate_conflict!(error)
  end
  private_class_method :credit_document!

  def self.credit_snapshot_version(invoice:, existing:)
    original = invoice.legal_snapshot
    existing&.legal_snapshot&.dig("version") || (original.is_a?(Hash) && original["version"] == 5 ? 5 : 4)
  end
  private_class_method :credit_snapshot_version

  def self.require_total_credit!(invoice:, original_lines:, original_fees:, fiscal:, credits:)
    lines = fiscal.fetch("lines").index_by { |line| line.fetch("original_line_id") }
    fees = fiscal.fetch("fees").index_by { |fee| fee.fetch("original_fee_id") }
    totals = fiscal.fetch("totals")
    original_totals = invoice.fiscal_snapshot.fetch("totals")
    complete_lines = original_lines.any? && lines.size == original_lines.size && original_lines.all? do |source|
      line = lines[source.id]
      line && BigDecimal(line.fetch("quantity")) == source.quantity &&
        line.fetch("base_cents") == source.base_cents && line.fetch("commercial_cents") == source.commercial_cents
    end
    complete_fees = fees.size == original_fees.size && original_fees.all? do |source|
      fee = fees[source.id]
      fee && fee.fetch("base_cents") == source.base_cents && fee.fetch("commercial_cents") == source.commercial_cents
    end
    complete_totals = %w[base_cents tax_cents total_cents].all? { |field| totals.fetch(field) == original_totals.fetch(field) }
    raise Invalid.new(:partial_credit_unavailable) unless credits.empty? && complete_lines && complete_fees && complete_totals
  end
  private_class_method :require_total_credit!

  def self.translate_conflict!(error)
    constraint = error.cause&.result&.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME)
    allowed = %w[index_billing_one_invoice_per_note index_billing_one_invoice_per_draft
      index_billing_documents_on_shop_id_and_request_key]
    raise error unless allowed.include?(constraint)

    raise Invalid.new(:conflict), cause: error
  end
  private_class_method :translate_conflict!

  def self.require_feature!
    raise FeatureDisabled unless BillingFeature.enabled?
  end
  private_class_method :require_feature!

  def self.require_locked_session!
    session = Session.find(Current.session.id)
    persisted_context = [ session.id, session.user_id, session.selected_shop_id, session.shop_context_version ]
    request_context = [ Current.session.id, Current.session.user_id, Current.session.selected_shop_id,
      Current.session.shop_context_version ]
    raise Pundit::NotAuthorizedError unless persisted_context == request_context

    ShopSelection.verify_locked_context!(session)
  end
  private_class_method :require_locked_session!

  def self.require_database_guards!
    installed = ActiveRecord::Base.connection.select_values(<<~SQL)
      SELECT t.tgname
      FROM pg_catalog.pg_trigger t
      JOIN pg_catalog.pg_class c ON c.oid = t.tgrelid
      JOIN pg_catalog.pg_proc p ON p.oid = t.tgfoid
      WHERE NOT t.tgisinternal AND t.tgenabled IN ('O', 'A')
        AND pg_catalog.pg_table_is_visible(c.oid) AND c.relnamespace = p.pronamespace
        AND t.tgqual IS NULL AND t.tgnargs = 0 AND p.pronargs = 0
        AND ((p.proname = 'prevent_billing_record_mutation' AND t.tgtype = 27 AND
          ((c.relname = 'billing_documents' AND t.tgname = 'billing_documents_immutable')
          OR (c.relname = 'billing_document_deliveries' AND t.tgname = 'billing_document_deliveries_immutable')
          OR (c.relname = 'billing_invoice_lines' AND t.tgname = 'billing_invoice_lines_immutable')
          OR (c.relname = 'billing_credit_lines' AND t.tgname = 'billing_credit_lines_immutable')
          OR (c.relname = 'billing_invoice_fees' AND t.tgname = 'billing_invoice_fees_immutable')
          OR (c.relname = 'billing_credit_fees' AND t.tgname = 'billing_credit_fees_immutable')))
          OR (c.relname = 'billing_issuers' AND t.tgname = 'billing_issuer_identity_immutable'
            AND p.proname = 'prevent_billing_issuer_identity_change' AND t.tgtype = 19))
    SQL
    raise SchemaUnavailable unless installed.uniq.size == 7
    legal_constraint = ActiveRecord::Base.connection.select_value(<<~SQL)
      SELECT EXISTS (
        SELECT 1 FROM pg_catalog.pg_constraint c
        JOIN pg_catalog.pg_class t ON t.oid = c.conrelid
        JOIN pg_catalog.pg_attribute a ON a.attrelid = t.oid AND a.attname = 'legal_snapshot' AND NOT a.attisdropped
        WHERE t.relname = 'billing_documents' AND pg_catalog.pg_table_is_visible(t.oid)
          AND c.conname = 'billing_document_legal_snapshot' AND c.contype = 'c'
      )
    SQL
    raise SchemaUnavailable unless legal_constraint
  end
  private_class_method :require_database_guards!

  def self.validate_key!(key)
    raise Invalid.new(:invalid_request_key) unless key.is_a?(String) &&
      /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i.match?(key)
  end
  private_class_method :validate_key!

  def self.authorized_notes!(user:, ids:, customer_id:)
    raise Pundit::NotAuthorizedError if ids.empty? || ids.uniq != ids

    notes = DeliveryNote.where(id: ids).order(:id).lock.to_a
    scope = InvoiceDraftReadableNotes.restrict(DeliveryNotePolicy::Scope.new(user, DeliveryNote).resolve, user:)
    visible = scope.where(id: ids).order(:id).pluck(:id)
    unless notes.map(&:id) == ids && visible == ids &&
        notes.all? { |note| note.anonymized_at.nil? && note.professional_customer_id == customer_id &&
          DeliveryNotePolicy.new(user, note).show? }
      raise Pundit::NotAuthorizedError
    end
    notes
  end
  private_class_method :authorized_notes!

  def self.verify_delivery_proofs!(notes:, deliveries:)
    unless notes.is_a?(Array) && notes.any? && deliveries.is_a?(Array) && deliveries.size == notes.size &&
        deliveries.all? { |delivery| delivery.is_a?(Hash) }
      raise Invalid.new(:source_mismatch)
    end
    by_id = deliveries.to_h { |delivery| [ delivery.fetch("note_id"), delivery ] }
    raise Invalid.new(:source_mismatch) unless by_id.size == notes.size

    proofs = BillingB2bDeliveryProofWorkflow.eligible_batch!(notes:)
    notes.each do |note|
      proof = proofs[note.id]
      unless proof && proof.actual_at.respond_to?(:to_time) && proof.actual_offset_seconds.is_a?(Integer)
        raise Invalid.new(:delivery_proof_unverified)
      end
      recorded = Time.iso8601(by_id.fetch(note.id).fetch("delivered_at"))
      unless recorded == proof.actual_at.to_time && recorded.utc_offset == proof.actual_offset_seconds
        raise Invalid.new(:source_mismatch)
      end
    end
  rescue BillingB2bDeliveryProofWorkflow::Ineligible => error
    raise Invalid.new(:delivery_proof_unverified), cause: error
  rescue KeyError, ArgumentError, TypeError => error
    raise Invalid.new(:source_mismatch), cause: error
  end
  private_class_method :verify_delivery_proofs!

  def self.fresh_produce_payment!(details:, deliveries:, issued_at:, actor_id:)
    input = fresh_produce_inputs!(details:, deliveries:)
    BillingB2bFreshProducePayment.call(deliveries: input.fetch(:deliveries), issued_at:,
      fiscal_year: input.fetch(:fiscal_year), late_approval: input.fetch(:late_approval), actor_id:)
  rescue BillingB2bFreshProducePayment::Invalid => error
    raise Invalid.new(error.code), cause: error
  end
  private_class_method :fresh_produce_payment!

  def self.preview_fresh_produce_payment!(details:, deliveries:, issued_at:)
    input = fresh_produce_inputs!(details:, deliveries:)
    BillingB2bFreshProducePayment.preview(deliveries: input.fetch(:deliveries), issued_at:,
      fiscal_year: input.fetch(:fiscal_year))
  rescue BillingB2bFreshProducePayment::Invalid => error
    raise Invalid.new(error.code), cause: error
  end
  private_class_method :preview_fresh_produce_payment!

  def self.fresh_produce_inputs!(details:, deliveries:)
    input = details[:fresh_produce] if details.is_a?(Hash)
    unless exact_keys?(input, %i[deliveries fiscal_year late_approval]) &&
        input[:deliveries].is_a?(Array) && input[:deliveries].size == deliveries.size
      raise Invalid.new(:legal_data_incomplete)
    end
    by_id = deliveries.index_by { |delivery| delivery.fetch("note_id") }
    choices = input[:deliveries].map do |entry|
      unless exact_keys?(entry, %i[note_id location eligibility contract]) && by_id.key?(entry[:note_id])
        raise Invalid.new(:legal_data_incomplete)
      end
      recorded = Time.iso8601(by_id.fetch(entry[:note_id]).fetch("delivered_at"))
      contract = entry[:contract]
      unless exact_keys?(contract, %i[kind due_on confirmed reference])
        raise Invalid.new(:unknown_contract_due_date)
      end
      contract = contract.merge(due_on: fresh_produce_date!(contract[:due_on])) if contract[:kind] == "date"
      {
        note_id: entry[:note_id], actual_at: recorded.getutc, actual_offset_seconds: recorded.utc_offset,
        location: entry[:location], eligibility: entry[:eligibility], contract:
      }
    end
    year = input[:fiscal_year]
    unless exact_keys?(year, %i[starts_on confirmed reference])
      raise Invalid.new(:unknown_fiscal_year)
    end
    fiscal_year = year.merge(starts_on: fresh_produce_date!(year[:starts_on]))
    { deliveries: choices, fiscal_year:, late_approval: input[:late_approval] }
  rescue ArgumentError, TypeError => error
    raise Invalid.new(:legal_data_incomplete), cause: error
  end
  private_class_method :fresh_produce_inputs!

  def self.fresh_produce_date!(value)
    return value if value.instance_of?(Date)
    raise Invalid.new(:legal_data_incomplete) unless value.is_a?(String) && value.match?(/\A\d{4}-\d{2}-\d{2}\z/)

    Date.iso8601(value)
  rescue Date::Error => error
    raise Invalid.new(:legal_data_incomplete), cause: error
  end
  private_class_method :fresh_produce_date!

  def self.exact_keys?(value, keys)
    value.is_a?(Hash) && value.size == keys.size && (value.keys - keys).empty?
  end
  private_class_method :exact_keys?

  def self.take_number_for_verified_deliveries!(issuer_id:, notes:, deliveries:)
    verify_delivery_proofs!(notes:, deliveries:)
    take_number!(issuer_id)
  end
  private_class_method :take_number_for_verified_deliveries!

  def self.verify_accepted_confirmations!(notes:, fiscal:)
    order_ids = notes.map(&:order_id).sort
    orders = Order.where(id: order_ids).order(:id).lock("FOR SHARE").index_by(&:id)
    events = OrderEvent.where(order_id: order_ids, action: %w[submit accept_price_change])
      .where("jsonb_exists(operation, ?)", "fiscal_confirmation").order(:order_id, :id)
      .lock("FOR SHARE").to_a.group_by(&:order_id)
    order_items = OrderItem.where(order_id: order_ids).order(:id).lock("FOR SHARE").to_a.group_by(&:order_id)
    sources = fiscal.fetch("sources").index_by { |source| source.fetch("source_note_id") }
    notes.each do |note|
      order = orders.fetch(note.order_id)
      summary = order.summary
      raise Invalid.new(:confirmation_mismatch) unless summary.is_a?(Hash)

      confirmation = summary["fiscal_confirmation"]
      last_event = events.fetch(order.id, []).last
      next if !summary.key?("fiscal_confirmation") && !last_event

      unless confirmation.is_a?(Hash) && last_event && last_event.operation["fiscal_confirmation"] == confirmation &&
          confirmation["version"] == 1 && confirmation["calculation_version"] == 1 && confirmation["currency"] == "EUR"
        raise Invalid.new(:confirmation_mismatch)
      end
      verify_confirmation_items!(confirmation:, note:, order_items: order_items.fetch(order.id, []))
      totals = sources.fetch(note.id).fetch("totals")
      expected = [ confirmation.fetch("total_ht_cents"), confirmation.fetch("tax_cents"), confirmation.fetch("total_ttc_cents") ]
      raise Invalid.new(:confirmation_mismatch) unless expected == totals.values_at("base_cents", "tax_cents", "total_cents")
      raise Invalid.new(:confirmation_mismatch) unless confirmation["fee_cents"] == note.snapshot["fee_cents"] &&
        confirmation["fee_price_basis"] == note.snapshot["fee_price_basis"] && confirmation["rates"].is_a?(Array) &&
        confirmation["rates"].all? { |rate| rate.is_a?(Hash) && rate["tax_rate_percent"].is_a?(String) }

      accepted_rates = confirmation.fetch("rates").index_by { |rate| BigDecimal(rate.fetch("tax_rate_percent")) }
      calculated_rates = totals.fetch("rates").index_by { |rate| BigDecimal(rate.fetch("tax_rate_percent")) }
      unless accepted_rates.size == confirmation.fetch("rates").size && accepted_rates.keys.sort == calculated_rates.keys.sort
        raise Invalid.new(:confirmation_mismatch)
      end
      calculated_rates.each do |rate, calculated|
        accepted = accepted_rates.fetch(rate)
        fees = fiscal.fetch("fees").select { |fee| fee.fetch("source_note_id") == note.id &&
          BigDecimal(fee.fetch("tax_rate_percent")) == rate }.sum { |fee| fee.fetch("base_cents") }
        unless accepted.values_at("total_ht_cents", "tax_cents", "total_ttc_cents", "fee_ht_cents") ==
            [ calculated.fetch("base_cents"), calculated.fetch("tax_cents"), calculated.fetch("total_cents"), fees ]
          raise Invalid.new(:confirmation_mismatch)
        end
      end
    end
  rescue KeyError, TypeError, ArgumentError => error
    raise Invalid.new(:confirmation_mismatch), cause: error
  end
  private_class_method :verify_accepted_confirmations!

  def self.verify_confirmation_items!(confirmation:, note:, order_items:)
    confirmed = confirmation.fetch("items")
    snapshot = note.snapshot.fetch("items")
    raise Invalid.new(:confirmation_mismatch) unless confirmed.is_a?(Array) && snapshot.is_a?(Array) &&
      confirmed.all? { |item| item.is_a?(Hash) } && snapshot.all? { |item| item.is_a?(Hash) } &&
      confirmed.size == order_items.size && snapshot.size == order_items.size

    by_product = confirmed.index_by { |item| item.fetch("product_id") }
    by_item = snapshot.index_by { |item| item.fetch("id") }
    raise Invalid.new(:confirmation_mismatch) unless by_product.size == confirmed.size && by_item.size == snapshot.size

    order_items.each do |item|
      accepted = by_product.fetch(item.product_id)
      frozen = by_item.fetch(item.id)
      fields = %w[unit_price_cents line_total_cents price_basis tax_treatment tax_legal_reference]
      unless fields.all? { |field| accepted[field] == frozen[field] } &&
          BigDecimal(accepted.fetch("quantity")) == BigDecimal(frozen.fetch("quantity")) &&
          BigDecimal(accepted.fetch("tax_rate_percent")) == BigDecimal(frozen.fetch("tax_rate_percent")) &&
          accepted["fiscal"] == frozen.fetch("price_rule").fetch("fiscal")
        raise Invalid.new(:confirmation_mismatch)
      end
    end
  end
  private_class_method :verify_confirmation_items!

  def self.issuer_for!(shop, expected_id: nil)
    assignment = BillingIssuerShop.lock.find_by!(shop_id: shop.id)
    raise Invalid.new(:issuer_mismatch) if expected_id && assignment.billing_issuer_id != expected_id

    ActsAsTenant.without_tenant do
      issuer = BillingIssuer.lock.find_by!(id: assignment.billing_issuer_id, shop_id: shop.id)
      { id: issuer.id, snapshot: { "legal_reference" => issuer.legal_reference, "legal_identity" => issuer.legal_identity.deep_dup } }
    end
  end
  private_class_method :issuer_for!

  def self.take_number!(issuer_id)
    ActsAsTenant.without_tenant do
      issuer = BillingIssuer.lock.find(issuer_id)
      number = issuer.next_number
      issuer.update!(next_number: number + 1)
      number
    end
  end
  private_class_method :take_number!

  def self.check_credit_budgets!(invoice:, original_lines:, original_fees:, fiscal:, amount:, credits:)
    raise Invalid.new(:commercial_credit_exceeded) if credits.sum(&:amount_cents) + amount > invoice.amount_cents

    prior = BillingCreditLine.where(original_invoice_id: invoice.id).to_a.group_by(&:billing_invoice_line_id)
    requested = fiscal.fetch("lines").index_by { |line| line.fetch("original_line_id") }
    original_lines.each do |source|
      rows = prior.fetch(source.id, [])
      line = requested[source.id]
      quantity = rows.sum(&:quantity) + (line ? BigDecimal(line.fetch("quantity")) : 0)
      base = rows.sum(&:base_cents) + (line ? line.fetch("base_cents") : 0)
      commercial = rows.sum(&:commercial_cents) + (line ? line.fetch("commercial_cents") : 0)
      if quantity > source.quantity || base > source.base_cents || commercial > source.commercial_cents
        raise Invalid.new(:line_budget_exceeded)
      end
      if quantity == source.quantity && (base != source.base_cents || commercial != source.commercial_cents)
        raise Invalid.new(:final_line_rounding_mismatch)
      end
    end
    prior_fees = BillingCreditFee.where(original_invoice_id: invoice.id).to_a.group_by(&:billing_invoice_fee_id)
    requested_fees = fiscal.fetch("fees").index_by { |fee| fee.fetch("original_fee_id") }
    original_fees.each do |source|
      rows = prior_fees.fetch(source.id, [])
      fee = requested_fees[source.id]
      base = rows.sum(&:base_cents) + (fee ? fee.fetch("base_cents") : 0)
      commercial = rows.sum(&:commercial_cents) + (fee ? fee.fetch("commercial_cents") : 0)
      raise Invalid.new(:fee_budget_exceeded) if base > source.base_cents || commercial > source.commercial_cents
      if commercial == source.commercial_cents && base != source.base_cents
        raise Invalid.new(:final_fee_rounding_mismatch)
      end
    end
    invoice.fiscal_snapshot.fetch("totals").fetch("rates").each do |rate|
      matching = (credits.map(&:fiscal_snapshot) + [ fiscal ]).flat_map { |payload| payload.fetch("totals").fetch("rates") }
        .select { |row| BigDecimal(row.fetch("tax_rate_percent")) == BigDecimal(rate.fetch("tax_rate_percent")) }
      fields = %w[base_cents tax_cents total_cents]
      used = fields.to_h { |field| [ field, matching.sum { |row| row.fetch(field) } ] }
      raise Invalid.new(:rate_budget_exceeded) if fields.any? { |field| used.fetch(field) > rate.fetch(field) }

      exhausted_lines = original_lines.select { |line| BigDecimal(line.data.fetch("tax_rate_percent")) == BigDecimal(rate.fetch("tax_rate_percent")) }.all? do |source|
        quantity = prior.fetch(source.id, []).sum(&:quantity)
        quantity += BigDecimal(requested[source.id].fetch("quantity")) if requested[source.id]
        quantity == source.quantity
      end
      exhausted_fees = original_fees.select { |fee| BigDecimal(fee.data.fetch("tax_rate_percent")) == BigDecimal(rate.fetch("tax_rate_percent")) }.all? do |source|
        commercial = prior_fees.fetch(source.id, []).sum(&:commercial_cents)
        commercial += requested_fees[source.id].fetch("commercial_cents") if requested_fees[source.id]
        commercial == source.commercial_cents
      end
      if exhausted_lines && exhausted_fees && fields.any? { |field| used.fetch(field) != rate.fetch(field) }
        raise Invalid.new(:final_rate_rounding_mismatch)
      end
    end
  end
  private_class_method :check_credit_budgets!

  def self.after_reduction!(invoice:, credits:, fiscal:)
    fields = %w[base_cents tax_cents]
    original_rates = invoice.fiscal_snapshot.fetch("totals").fetch("rates")
    remaining = {}
    original_rates.each do |row|
      rate = BigDecimal(row.fetch("tax_rate_percent"))
      raise Invalid.new(:invalid_frozen_totals) if remaining.key?(rate)

      amounts = fields.to_h { |field| [ field, row.fetch(field) ] }
      raise Invalid.new(:invalid_frozen_totals) unless amounts.values.all? { |value| value.is_a?(Integer) && value >= 0 }

      remaining[rate] = { "tax_rate_percent" => row.fetch("tax_rate_percent") }.merge(amounts)
    end
    (credits.map(&:fiscal_snapshot) + [ fiscal ]).each do |snapshot|
      seen = []
      snapshot.fetch("totals").fetch("rates").each do |row|
        rate = BigDecimal(row.fetch("tax_rate_percent"))
        raise Invalid.new(:invalid_frozen_totals) if seen.include?(rate) || !remaining.key?(rate)

        seen << rate
        fields.each do |field|
          value = row.fetch(field)
          raise Invalid.new(:invalid_frozen_totals) unless value.is_a?(Integer) && value >= 0

          remaining.fetch(rate)[field] -= value
          raise Invalid.new(:rate_budget_exceeded) if remaining.fetch(rate).fetch(field).negative?
        end
      end
    end
    { "rates" => remaining.values }
  rescue KeyError, ArgumentError, TypeError => error
    raise Invalid.new(:invalid_frozen_totals), cause: error
  end
  private_class_method :after_reduction!
end
