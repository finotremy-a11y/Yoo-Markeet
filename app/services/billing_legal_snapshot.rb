require "bigdecimal"
require "date"
require "time"

class BillingLegalSnapshot
  ISSUER_FIELDS = %i[name address billing_address siren siret vat_number legal_form registration capital].freeze
  CUSTOMER_FIELDS = %i[name address siren billing_address_id].freeze
  PAYMENT_FIELDS = %i[due_on discount_conditions late_penalty_rate recovery_indemnity_cents].freeze
  OPERATION_FIELDS = %i[category domestic vat_on_debits deliveries].freeze
  GAEC_CAPITAL = /\A(?:capital(?: social)?(?:\s+(?:fixe|variable))?\s*:\s*)?(?<integer>\d+|\d{1,3}(?:[ \u00a0\u202f]\d{3})+)(?:[,.](?<fraction>\d{1,2}))?\s*(?:€|EUR)\z/i

  def self.gaec_capital_display!(capital)
    match = capital.match(GAEC_CAPITAL)
    raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless match

    integer = match[:integer].delete(" \u00a0\u202f").reverse.gsub(/(\d{3})(?=\d)/, '\1 ').reverse
    "#{integer},#{match[:fraction].to_s.ljust(2, '0')} €"
  end

  def self.invoice!(details:, issuer:, customer:, deliveries:, actor:, fiscal:, snapshot_version: 4, fresh_payment: nil)
    raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless [ 1, 2, 3, 4, 5 ].include?(snapshot_version) &&
      (snapshot_version == 5 || fresh_payment.nil?)

    fields = %i[issuer customer payment operation]
    fields += [ :exemption_confirmations ] if snapshot_version >= 3
    fields += [ :declarations ] if snapshot_version >= 4
    validate_keys!(details, fields)
    identity = identity!(issuer: details[:issuer], customer: details[:customer], issuer_snapshot: issuer, customer_record: customer)
    unless deliveries.all? { |delivery| delivery.dig("content", "professional", "name") == identity.dig("customer", "name") }
      raise BillingWorkflow::Invalid.new(:legal_identity_changed)
    end
    payment = details[:payment]
    operation = details[:operation]
    validate_keys!(operation, OPERATION_FIELDS)
    raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless operation[:domestic] == true &&
      %w[goods services mixed].include?(operation[:category]) &&
      [ true, false ].include?(operation[:vat_on_debits])
    if snapshot_version >= 4 && (operation[:category] != "goods" || operation[:vat_on_debits] != false)
      raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
    end
    confirmed = operation[:deliveries]
    raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless confirmed.is_a?(Array) && confirmed.size == deliveries.size

    confirmed.each do |entry|
      delivery_fields = %i[note_id address]
      delivery_fields += [ :purchase_order_references ] if snapshot_version >= 2
      delivery_fields += %i[purchase_order_status fee] if snapshot_version >= 3
      validate_keys!(entry, delivery_fields)
      validate_text!(entry[:address])
      raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless entry[:note_id].is_a?(Integer) && entry[:note_id].positive?
      if snapshot_version >= 2
        references = entry[:purchase_order_references]
        raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless references.is_a?(Array) && references.uniq == references

        references.each { |reference| validate_text!(reference) }
        if snapshot_version >= 3
          valid_status = entry[:purchase_order_status] == "none" && references.empty? ||
            entry[:purchase_order_status] == "present" && references.any?
          raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless valid_status
        end
      end
    end
    by_id = confirmed.index_by { |entry| entry[:note_id] }
    raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless by_id.size == confirmed.size &&
      by_id.keys.sort == deliveries.map { |delivery| delivery.fetch("note_id") }.sort

    frozen_deliveries = deliveries.map do |delivery|
      id = delivery.fetch("note_id")
      frozen = { "note_id" => id, "delivered_at" => delivery.fetch("delivered_at"), "address" => by_id.fetch(id).fetch(:address) }
      frozen["purchase_order_references"] = by_id.fetch(id).fetch(:purchase_order_references).dup if snapshot_version >= 2
      if snapshot_version >= 3
        declaration = by_id.fetch(id)
        frozen["purchase_order_status"] = declaration.fetch(:purchase_order_status)
        frozen["fee"] = fee!(declaration.fetch(:fee), delivery.fetch("content").fetch("fee_cents"))
      end
      frozen
    end
    fresh = fresh_payment!(fresh_payment, deliveries:) if snapshot_version == 5
    frozen_payment = snapshot_version >= 3 ? structured_payment!(payment, deliveries:, fresh:) : legacy_payment!(payment)
    frozen_payment["fresh_produce"] = fresh if fresh
    snapshot = {
      "version" => snapshot_version, "issuer" => identity.fetch("issuer"), "customer" => identity.fetch("customer"),
      "payment" => frozen_payment,
      "operation" => { "category" => operation[:category], "domestic" => true, "vat_on_debits" => operation[:vat_on_debits],
        "deliveries" => frozen_deliveries },
      "confirmed_by_id" => actor.id, "confirmed_at" => Time.current.iso8601(6)
    }
    snapshot["exemption_confirmations"] = exemptions!(details[:exemption_confirmations], fiscal:) if snapshot_version >= 3
    snapshot["declarations"] = declarations!(details[:declarations], identity:, deliveries:) if snapshot_version >= 4
    snapshot
  end

  def self.legacy_payment!(payment)
    validate_keys!(payment, PAYMENT_FIELDS)
    %i[discount_conditions late_penalty_rate].each { |field| validate_text!(payment[field]) }
    raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless payment[:recovery_indemnity_cents] == 4000

    payment.stringify_keys.merge("due_on" => parse_date!(payment[:due_on]).iso8601)
  end
  private_class_method :legacy_payment!

  def self.fee!(fee, amount)
    raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless amount.is_a?(Integer) && amount >= 0
    if amount.zero?
      raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless fee.nil?

      return nil
    end
    validate_keys!(fee, %i[kind description])
    raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless fee[:kind] == "accessory"

    validate_text!(fee[:description])
    fee.stringify_keys
  end
  private_class_method :fee!

  def self.structured_payment!(payment, deliveries:, fresh: nil)
    validate_keys!(payment, %i[due_on deadlines discount late_penalty recovery_indemnity_cents])
    raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless payment[:recovery_indemnity_cents] == 4000

    due_on = parse_date!(payment[:due_on])
    if fresh && due_on.iso8601 != fresh.fetch("due_on")
      raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
    end
    deadlines = payment[:deadlines]
    unless deadlines.is_a?(Array) && deadlines.size == deliveries.size
      raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
    end
    by_id = deliveries.index_by { |delivery| delivery.fetch("note_id") }
    seen = []
    frozen_deadlines = deadlines.map do |entry|
      validate_keys!(entry, %i[note_id latest_due_on validation_reference source_terms_confirmed])
      id = entry[:note_id]
      raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless id.is_a?(Integer) && by_id.key?(id) && !seen.include?(id)

      seen << id
      latest = parse_date!(entry[:latest_due_on])
      validate_text!(entry[:validation_reference])
      if fresh
        calculated = fresh.fetch("deadlines").find { |deadline| deadline.fetch("note_id") == id }
        raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless calculated && latest.iso8601 == calculated.fetch("initial_due_on")
      end
      if due_on > latest && !(fresh && fresh.fetch("payable_on_receipt") && latest < Date.iso8601(fresh.fetch("issued_on")))
        raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
      end

      terms = by_id.fetch(id).dig("content", "professional", "payment_terms")
      unless terms.nil? || terms.is_a?(String) && terms.valid_encoding?
        raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
      end
      if terms.present?
        validate_text!(terms)
        raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless entry[:source_terms_confirmed] == true
      elsif !entry[:source_terms_confirmed].nil?
        raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
      end
      { "note_id" => id, "latest_due_on" => latest.iso8601, "validation_reference" => entry[:validation_reference],
        "source_payment_terms" => terms.presence, "source_terms_confirmed" => entry[:source_terms_confirmed] }
    end
    discount = payment[:discount]
    raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless discount.is_a?(Hash)

    case discount[:kind]
    when "none"
      validate_keys!(discount, %i[kind])
    when "percentage"
      validate_keys!(discount, %i[kind rate_percent base until_on])
      validate_percent!(discount[:rate_percent], maximum: 100)
      raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless %w[invoice_ht invoice_ttc].include?(discount[:base]) &&
        parse_date!(discount[:until_on]) < due_on
    else
      raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
    end
    penalty = payment[:late_penalty]
    raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless penalty.is_a?(Hash)

    case penalty[:kind]
    when "fixed_annual_rate"
      validate_keys!(penalty, %i[kind rate_percent validation_reference])
      validate_percent!(penalty[:rate_percent])
    when "ecb_plus_10_points"
      validate_keys!(penalty, %i[kind validation_reference])
    else
      raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
    end
    validate_text!(penalty[:validation_reference])
    { "due_on" => due_on.iso8601, "deadlines" => frozen_deadlines, "discount" => discount.stringify_keys,
      "late_penalty" => penalty.stringify_keys, "recovery_indemnity_cents" => 4000 }
  end
  private_class_method :structured_payment!

  def self.fresh_payment!(result, deliveries:)
    unless result.is_a?(BillingB2bFreshProducePayment::Result) && result.issued_on.instance_of?(Date) &&
        result.due_on.instance_of?(Date) && [ true, false ].include?(result.payable_on_receipt)
      raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
    end
    validate_iso_time!(result.issued_at)
    deadlines = result.deadlines
    unless deadlines.is_a?(Array) && deadlines.any? && deadlines.size == deliveries.size
      raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
    end
    keys = %w[note_id delivered_on legal_due_on contract_kind contract_due_on initial_due_on
      delivery_zone delivery_territory location_reference eligibility_reference contract_reference]
    dates = deadlines.map do |entry|
      validate_keys!(entry, keys)
      unless entry["note_id"].is_a?(Integer) && entry["note_id"].positive?
        raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
      end
      unless entry["delivery_zone"] == "Europe/Paris" && entry["delivery_territory"] == "metropolitan_france"
        raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
      end
      parse_date!(entry["delivered_on"])
      legal = parse_date!(entry["legal_due_on"])
      initial = parse_date!(entry["initial_due_on"])
      contract = case entry["contract_kind"]
      when "none"
        raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless entry["contract_due_on"].nil?
        nil
      when "date"
        parse_date!(entry["contract_due_on"])
      else
        raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
      end
      unless initial == [ legal, contract ].compact.min
        raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
      end
      %w[location_reference eligibility_reference contract_reference].each { |key| validate_text!(entry[key]) }
      initial
    end
    ids = deadlines.map { |entry| entry.fetch("note_id") }
    unless ids.uniq.size == ids.size && ids.sort == deliveries.map { |delivery| delivery.fetch("note_id") }.sort
      raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
    end
    overdue = dates.min < result.issued_on
    unless result.payable_on_receipt == overdue && result.due_on == (overdue ? result.issued_on : dates.min)
      raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
    end
    approval = result.late_approval
    if overdue
      validate_keys!(approval, %w[reason confirmed_by_id confirmed_at])
      validate_text!(approval["reason"])
      unless approval["confirmed_by_id"].is_a?(Integer) && approval["confirmed_by_id"].positive?
        raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
      end
      validate_iso_time!(approval["confirmed_at"])
    elsif !approval.nil?
      raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
    end
    notice = result.accounting_notice
    validate_keys!(notice, %w[fiscal_year_start_on fiscal_year_reference prior_exercise_note_ids])
    parse_date!(notice["fiscal_year_start_on"])
    validate_text!(notice["fiscal_year_reference"])
    prior_ids = notice["prior_exercise_note_ids"]
    unless prior_ids.is_a?(Array) && prior_ids.uniq.size == prior_ids.size && (prior_ids - ids).empty?
      raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
    end
    { "issued_at" => result.issued_at, "issued_on" => result.issued_on.iso8601, "due_on" => result.due_on.iso8601,
      "payable_on_receipt" => result.payable_on_receipt, "deadlines" => deadlines,
      "late_approval" => approval, "accounting_notice" => notice }.deep_dup
  end
  private_class_method :fresh_payment!

  def self.validate_iso_time!(value)
    raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless value.is_a?(String)

    Time.iso8601(value)
  rescue ArgumentError
    raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
  end
  private_class_method :validate_iso_time!

  def self.validate_percent!(value, maximum: nil)
    unless value.is_a?(String) && value.match?(/\A(?:0|[1-9]\d{0,6})(?:\.\d{1,4})?\z/)
      raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
    end
    number = BigDecimal(value)
    raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless number.positive? && (maximum.nil? || number <= maximum)
  end
  private_class_method :validate_percent!

  def self.exemptions!(confirmations, fiscal:)
    raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless confirmations.is_a?(Array)

    expected = (fiscal.fetch("lines") + fiscal.fetch("fees")).select { |entry| entry["tax_treatment"] == "exempt" }
      .map { |entry| entry.fetch("tax_legal_reference") }.uniq
    frozen = confirmations.map do |entry|
      validate_keys!(entry, %i[tax_legal_reference legal_mention confirmed])
      validate_text!(entry[:tax_legal_reference])
      validate_text!(entry[:legal_mention])
      raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless entry[:confirmed] == true

      entry.stringify_keys
    end
    references = frozen.map { |entry| entry.fetch("tax_legal_reference") }
    unless references.uniq.size == references.size && references.sort == expected.sort
      raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
    end
    frozen
  end
  private_class_method :exemptions!

  def self.credit!(confirmation:, invoice:, issuer:, customer:, actor:, credit_intention: nil, declarations: nil, snapshot_version: 4)
    original = invoice.legal_snapshot
    raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless original.is_a?(Hash) && [ 1, 2, 3, 4, 5 ].include?(original["version"])

    validate_keys!(confirmation, %i[issuer customer])
    identity = identity!(issuer: confirmation[:issuer], customer: confirmation[:customer],
      issuer_snapshot: issuer, customer_record: customer)
    unless identity["issuer"] == original["issuer"] && identity["customer"] == original["customer"]
      raise BillingWorkflow::Invalid.new(:legal_identity_changed)
    end

    result = original.deep_dup.merge("confirmed_by_id" => actor.id, "confirmed_at" => Time.current.iso8601(6))
    if [ 4, 5 ].include?(snapshot_version)
      unless (snapshot_version == 4 ? [ 3, 4 ] : [ 5 ]).include?(original["version"]) &&
          %w[original_invoice next_invoice refund].include?(credit_intention) &&
          original.dig("operation", "category") == "goods" && original.dig("operation", "domestic") == true &&
          original.dig("operation", "vat_on_debits") == false
        raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
      end
      if original["version"] >= 4
        raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless declarations.nil? && original["declarations"].is_a?(Hash)
      else
        unless invoice.snapshot.is_a?(Hash) && invoice.snapshot["deliveries"].is_a?(Array) && invoice.snapshot["deliveries"].any?
          raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
        end
        result["declarations"] = declarations!(declarations, identity: original,
          deliveries: invoice.snapshot.fetch("deliveries"))
      end
      result["version"] = snapshot_version
      result["credit_intention"] = credit_intention
    elsif snapshot_version != original["version"] || !credit_intention.nil? || !declarations.nil?
      raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
    end
    result
  end

  def self.declarations!(declarations, identity:, deliveries:)
    validate_keys!(declarations, %i[transaction customer_vat_number gaec])
    raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless declarations[:transaction] == "french_domestic_non_reverse_charge"

    vat = declarations[:customer_vat_number]
    validate_text!(vat) unless vat.nil?
    frozen_vat_numbers = deliveries.filter_map { |delivery| delivery.dig("content", "professional", "vat_number").presence }
    frozen_vat_numbers << identity.dig("customer", "vat_number") if identity.dig("customer", "vat_number").present?
    unless vat.nil? || frozen_vat_numbers.all? { |value| value == vat }
      raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
    end
    gaec = declarations[:gaec]
    issuer = identity.fetch("issuer")
    gaec_pattern = /\bGAEC\b|groupement agricole d['’]exploitation en commun/i
    is_gaec = issuer.fetch("legal_form").match?(gaec_pattern)
    if issuer.fetch("name").match?(gaec_pattern) && !is_gaec
      raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
    end
    raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless gaec.is_a?(Hash)

    case gaec[:status]
    when "not_gaec"
      validate_keys!(gaec, %i[status])
      raise BillingWorkflow::Invalid.new(:legal_data_incomplete) if is_gaec
    when "approved"
      validate_keys!(gaec, %i[status confirmed capital_nature])
      unless is_gaec && gaec[:confirmed] == true && %w[fixed variable].include?(gaec[:capital_nature])
        raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
      end
      capital = issuer.fetch("capital")
      if !capital.match?(GAEC_CAPITAL) ||
          capital.match?(/\b(?:capital\s+)?variable\b/i) && gaec[:capital_nature] != "variable" ||
          capital.match?(/\b(?:capital\s+)?fixe\b/i) && gaec[:capital_nature] != "fixed"
        raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
      end
    else
      raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
    end
    { "transaction" => declarations[:transaction], "customer_vat_number" => vat, "gaec" => gaec.stringify_keys }
  end
  private_class_method :declarations!

  def self.identity!(issuer:, customer:, issuer_snapshot:, customer_record:)
    validate_keys!(issuer, ISSUER_FIELDS)
    validate_keys!(customer, CUSTOMER_FIELDS)
    ISSUER_FIELDS.each { |field| validate_text!(issuer[field]) }
    (CUSTOMER_FIELDS - [ :billing_address_id ]).each { |field| validate_text!(customer[field]) }
    unless issuer[:siren].match?(/\A\d{9}\z/) && issuer[:siret].match?(/\A\d{14}\z/) &&
        issuer[:siret].start_with?(issuer[:siren]) && customer[:siren].match?(/\A\d{9}\z/) &&
        customer[:billing_address_id].is_a?(Integer) && customer[:billing_address_id].positive?
      raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
    end
    frozen_issuer = issuer_snapshot.fetch("legal_identity")
    unless frozen_issuer.is_a?(Hash) && frozen_issuer["name"] == issuer[:name] &&
        ISSUER_FIELDS.all? { |field| !frozen_issuer.key?(field.to_s) || frozen_issuer[field.to_s] == issuer[field] } &&
        customer_record.name == customer[:name]
      raise BillingWorkflow::Invalid.new(:legal_identity_changed)
    end
    address = ProfessionalAddress.lock.find_by(id: customer[:billing_address_id], professional_customer_id: customer_record.id,
      shop_id: customer_record.shop_id, purpose: "billing", archived_at: nil)
    raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless address&.address.present?

    { "issuer" => issuer.stringify_keys, "customer" => customer.stringify_keys.merge("billing_address" => address.address) }
  end
  private_class_method :identity!

  def self.validate_keys!(value, keys)
    raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless value.is_a?(Hash) &&
      value.size == keys.size && keys.all? { |key| value.key?(key) }
  end
  private_class_method :validate_keys!

  def self.validate_text!(value)
    unless value.is_a?(String) && value.valid_encoding? && value.strip.present? && value.length <= 2000
      raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
    end
  end
  private_class_method :validate_text!

  def self.parse_date!(value)
    raise BillingWorkflow::Invalid.new(:legal_data_incomplete) unless value.is_a?(String) && value.match?(/\A\d{4}-\d{2}-\d{2}\z/)

    Date.iso8601(value)
  rescue Date::Error
    raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
  end
  private_class_method :parse_date!
end
