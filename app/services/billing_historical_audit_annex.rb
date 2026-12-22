class BillingHistoricalAuditAnnex
  class Invalid < StandardError; end
  class Conflict < Invalid; end

  UUID = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/
  FIELDS = %w[order_reference delivery identity issue_date tax_breakdown accounting_match evidence].freeze
  SEARCH_STATUSES = %w[pending not_found documented].freeze
  BLOCKERS = %w[no_evidence tax_uncertain date_unknown document_mismatch identity_uncertain
    partial_credit payment_difference dispute_archive].freeze
  SYNTHETIC_EVIDENCE = {
    "SYNTHETIC_ORDER" => "order", "SYNTHETIC_DELIVERY" => "delivery",
    "SYNTHETIC_ACCOUNTING" => "accounting", "SYNTHETIC_PAYMENT_PROOF" => "payment_proof",
    "SYNTHETIC_CORRESPONDENCE" => "correspondence", "SYNTHETIC_IDENTITY" => "identity",
    "SYNTHETIC_ORIGINAL" => "original_document", "SYNTHETIC_DECISION" => "written_decision"
  }.freeze
  private_constant :UUID, :FIELDS, :SEARCH_STATUSES, :BLOCKERS, :SYNTHETIC_EVIDENCE

  def self.create_case!(actor:, invoice_id:, request_key:)
    validate_key!(request_key)
    raise Invalid, "Invalid invoice" unless positive_id?(invoice_id)

    with_access!(actor:) do |user, shop|
      invoice = BillingDocumentPolicy::Scope.new(user, BillingDocument.where(shop_id: shop.id, kind: "invoice"))
        .resolve.find_by(id: invoice_id)
      raise Pundit::NotAuthorizedError unless invoice && BillingDocumentPolicy.new(user, invoice).show?

      candidate = BillingHistoricalAuditCase.new(shop:, invoice:, created_by: user, request_key:)
      raise Pundit::NotAuthorizedError unless BillingHistoricalAuditCasePolicy.new(user, candidate).create?

      existing = BillingHistoricalAuditCase.find_by(shop_id: shop.id, request_key:)
      if existing
        raise Conflict, "Historical audit key reused" unless existing.invoice_id == invoice.id &&
          existing.created_by_id == user.id

        next existing
      end
      raise Conflict, "Invoice already has a historical audit case" if
        BillingHistoricalAuditCase.exists?(shop_id: shop.id, invoice_id: invoice.id)

      candidate.save!
      candidate.reload
    end
  end

  def self.record!(actor:, case_id:, event_type:, payload:, request_key:, professional_customer_id: nil,
      protected_details: nil, expected_event_no: nil)
    validate_key!(request_key)
    raise Invalid, "Invalid audit case" unless positive_id?(case_id)
    if professional_customer_id && !positive_id?(professional_customer_id)
      raise Invalid, "Invalid customer"
    end
    normalized = validate_payload!(event_type, payload)

    with_case!(actor:, case_id:, action: event_type == "approval_recorded" ? :approve? : :record?) do |user, audit_case|
      lock_case!(audit_case)
      prior = BillingHistoricalAuditEvent.find_by(shop_id: audit_case.shop_id, request_key:)
      if prior
        same = prior.audit_case_id == audit_case.id && prior.actor_id == user.id &&
          prior.event_type == event_type && prior.professional_customer_id == professional_customer_id &&
          prior.payload == normalized && prior.protected_details == protected_details
        raise Conflict, "Historical audit key reused" unless same

        next prior
      end

      if professional_customer_id && !ProfessionalCustomer.exists?(id: professional_customer_id, shop_id: audit_case.shop_id)
        raise Invalid, "Invalid customer"
      end
      latest = audit_case.events.order(event_no: :desc).first
      if event_type == "approval_recorded"
        unless positive_id?(expected_event_no) && latest&.event_no == expected_event_no
          raise Conflict, "Historical audit facts changed"
        end
        verify_synthetic_approval!(audit_case, normalized, professional_customer_id, protected_details)
      elsif protected_details
        raise Invalid, "Protected details are not accepted for this event"
      end

      audit_case.events.create!(shop_id: audit_case.shop_id, actor_id: user.id, event_type:, payload: normalized,
        professional_customer_id:, protected_details:, request_key:).reload
    end
  end

  def self.review_status!(actor:, case_id:)
    with_case!(actor:, case_id:, action: :show?) do |_user, audit_case|
      lock_case!(audit_case)
      latest = audit_case.events.order(event_no: :desc).first
      latest&.event_type == "approval_recorded" ? :synthetic_approved_for_review : :blocked
    end
  end

  def self.with_case!(actor:, case_id:, action:)
    raise Invalid, "Invalid audit case" unless positive_id?(case_id)

    with_access!(actor:) do |user, _shop|
      audit_case = BillingHistoricalAuditCasePolicy::Scope.new(user, BillingHistoricalAuditCase.all)
        .resolve.find_by(id: case_id)
      raise Pundit::NotAuthorizedError unless audit_case &&
        BillingHistoricalAuditCasePolicy.new(user, audit_case).public_send(action)

      yield user, audit_case
    end
  end
  private_class_method :with_case!

  def self.with_access!(actor:)
    BillingHistoricalAuditGuard.verify!
    raise Invalid, "Ambient transactions are not supported" if ActiveRecord::Base.connection.transaction_open?
    session = Current.session
    tenant_id = ActsAsTenant.current_tenant&.id
    unless actor.is_a?(User) && positive_id?(actor.id) && positive_id?(tenant_id) &&
        session&.user_id == actor.id && session.selected_shop_id == tenant_id
      raise Pundit::NotAuthorizedError
    end
    snapshot = [ session.id, session.selected_shop_id, session.shop_context_version ]

    ApplicationRecord.transaction do
      BillingHistoricalAuditGuard.verify!
      user = User.lock("FOR NO KEY UPDATE").find_by(id: actor.id)
      session = Session.lock.find_by(id: snapshot.first, user_id: actor.id)
      unless user&.active? && user.seller? && session && !session.restricted? &&
          [ session.id, session.selected_shop_id, session.shop_context_version ] == snapshot &&
          BillingB2cHandoverAccess.send(:valid_age?, user, session)
        raise Pundit::NotAuthorizedError
      end
      ShopSelection.verify_locked_context!(session)
      shop = Shop.lock.find_by(id: tenant_id)
      raise Pundit::NotAuthorizedError unless shop && shop.closed_at.nil?

      access = ShopAccess.for(user:, shop:)
      raise Pundit::NotAuthorizedError unless access&.owner?

      Current.set(session:, shop_access: access) { yield user, shop }
    end
  end
  private_class_method :with_access!

  def self.lock_case!(audit_case)
    connection = ActiveRecord::Base.connection
    id = ActiveRecord::Relation::QueryAttribute.new("case_id", audit_case.id, ActiveRecord::Type::Integer.new)
    connection.exec_query(
      "SELECT pg_catalog.pg_advisory_xact_lock(public.billing_historical_audit_lock_key($1::bigint))::text",
      "Historical audit lock", [ id ]
    )
  end
  private_class_method :lock_case!

  def self.validate_payload!(event_type, payload)
    raise Invalid, "Invalid payload" unless payload.is_a?(Hash) && payload.keys.all? { |key| key.is_a?(String) }
    expected = case event_type
    when "search_recorded" then %w[version missing_fields research_status]
    when "evidence_recorded" then %w[version evidence_kind reference]
    when "blocked" then %w[version blocker_codes]
    when "approval_recorded" then %w[version validator_role validation_date decision_reference evidence_event_ids]
    else raise Invalid, "Invalid event type"
    end
    unless payload.keys.sort == expected.sort && payload["version"].is_a?(Integer) && payload["version"] == 1
      raise Invalid, "Invalid payload keys"
    end

    case event_type
    when "search_recorded"
      validate_list!(payload["missing_fields"], FIELDS)
      raise Invalid, "Invalid research status" unless SEARCH_STATUSES.include?(payload["research_status"])
    when "evidence_recorded"
      unless SYNTHETIC_EVIDENCE[payload["reference"]] == payload["evidence_kind"]
        raise Invalid, "Only registered synthetic evidence is available"
      end
    when "blocked"
      validate_list!(payload["blocker_codes"], BLOCKERS)
    when "approval_recorded"
      raise Invalid, "Synthetic validator unavailable" unless payload["validator_role"] == "accountant" &&
        payload["decision_reference"] == "SYNTHETIC_DECISION"
      date = payload["validation_date"]
      begin
        unless date.is_a?(String) && Date.iso8601(date).iso8601 == date && Date.iso8601(date) <= Date.current
          raise Invalid, "Invalid validation date"
        end
      rescue Date::Error
        raise Invalid, "Invalid validation date"
      end
      ids = payload["evidence_event_ids"]
      unless ids.is_a?(Array) && ids.size.between?(1, 20) && ids.uniq == ids &&
          ids.all? { |id| id.is_a?(String) && id.match?(/\A[1-9][0-9]{0,18}\z/) && id.to_i <= 9_223_372_036_854_775_807 }
        raise Invalid, "Invalid evidence identifiers"
      end
    end
    payload.deep_dup
  end
  private_class_method :validate_payload!

  def self.validate_list!(value, allowed)
    raise Invalid, "Invalid list" unless value.is_a?(Array) && value.any? &&
      value.size <= allowed.size && value.uniq == value && value.all? { |entry| allowed.include?(entry) }
  end
  private_class_method :validate_list!

  def self.verify_synthetic_approval!(audit_case, payload, customer_id, protected_details)
    unless positive_id?(customer_id) && protected_details == '{"validator_name":"SYNTHETIC_ACCOUNTANT"}'
      raise Invalid, "Synthetic validation identity unavailable"
    end
    note_ids = BillingDocumentDelivery.where(shop_id: audit_case.shop_id, billing_document_id: audit_case.invoice_id)
      .select(:delivery_note_id)
    notes = DeliveryNote.where(shop_id: audit_case.shop_id, id: note_ids)
    customer_ids = notes.distinct.limit(2).pluck(:professional_customer_id)
    unless customer_ids == [ customer_id ] &&
        (audit_case.invoice.invoice_draft.professional_customer_id.nil? ||
          audit_case.invoice.invoice_draft.professional_customer_id == customer_id)
      raise Invalid, "Historical customer is absent or ambiguous"
    end
    evidence = audit_case.events.where(event_type: "evidence_recorded", id: payload.fetch("evidence_event_ids")).to_a
    references = evidence.map { |event| event.payload["reference"] }
    unless evidence.size == payload.fetch("evidence_event_ids").size &&
        (%w[SYNTHETIC_ORDER SYNTHETIC_DELIVERY SYNTHETIC_DECISION] - references).empty? &&
        references.include?(payload.fetch("decision_reference"))
      raise Invalid, "Synthetic decision and evidence required"
    end
    blockers = audit_case.events.where(event_type: "blocked").pluck(:payload)
    if blockers.any? { |entry| (entry.fetch("blocker_codes", []) & %w[partial_credit payment_difference dispute_archive]).any? }
      raise Invalid, "This historical case remains blocked"
    end
  end
  private_class_method :verify_synthetic_approval!

  def self.validate_key!(key)
    raise Invalid, "Invalid request key" unless key.is_a?(String) && UUID.match?(key)
  end
  private_class_method :validate_key!

  def self.positive_id?(id)
    id.is_a?(Integer) && id.positive? && id <= 9_223_372_036_854_775_807
  end
  private_class_method :positive_id?
end
