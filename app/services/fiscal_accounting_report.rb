require "csv"

class FiscalAccountingReport
  DOCUMENT_COLUMNS = %w[
    emetteur_id client_id type_piece piece_id numero_piece version statut piece_origine_id
    date_emission date_echeance date_livraison periode_debut periode_fin devise taux_tva_pct
    produits_ht_net remise_ht_incluse frais_ht total_ht tva total_ttc
  ].freeze
  SOURCE_COLUMNS = %w[
    emetteur_id type_piece piece_id version type_source source_id date_source
  ].freeze
  DOCUMENT_TYPES = %w[commande bon_livraison preparation facture avoir].freeze
  TEXT_FIELDS = %i[issuer_id client_id type_piece piece_id piece_number status origin_id currency].freeze
  DATE_FIELDS = %i[issue_date due_date delivery_date period_start period_end].freeze
  AMOUNT_FIELDS = %i[products_ht_cents discount_ht_cents fee_ht_cents total_ht_cents tax_cents total_ttc_cents].freeze
  DOCUMENT_ROW_FIELDS = %i[
    issuer_id client_id type_piece piece_id piece_number version status origin_id issue_date due_date
    delivery_date period_start period_end currency tax_rate_percent products_ht_cents discount_ht_cents
    fee_ht_cents total_ht_cents tax_cents total_ttc_cents
  ].freeze

  class Invalid < ArgumentError
    attr_reader :code, :source_id

    def initialize(code, source_id = nil)
      @code = code
      @source_id = source_id
      super("Invalid fiscal accounting report: #{code}")
    end
  end

  class Duplicate < Invalid; end
  class Conflict < Invalid; end
  class Mismatch < Invalid
    attr_reader :field, :expected, :actual, :difference

    def initialize(source_id:, field:, expected:, actual:)
      @field, @expected, @actual = field, expected, actual
      @difference = actual - expected if actual.is_a?(Integer) && expected.is_a?(Integer)
      super(:commercial_mismatch, source_id)
    end
  end

  Result = Data.define(:documents_csv, :sources_csv)

  def self.call(documents:)
    raise Invalid.new(:missing_documents) unless documents.is_a?(Array) && documents.any?

    documents.each { |document| validate_document!(document) }
    rows = []
    links = []
    seen = {}
    documents.sort_by { |document| document.fetch(:piece_id).to_s }.each do |document|
      calculated = document.fetch(:rates)
      calculated.sort_by { |rate| rate.fetch(:tax_rate_percent) }.each do |rate|
        row = document_row(document, rate)
        key = row.values_at(:issuer_id, :type_piece, :piece_id, :version, :tax_rate_percent).map(&:to_s)
        if seen.key?(key)
          raise (seen.fetch(key) == row ? Duplicate : Conflict).new(:duplicate_document_rate, document[:piece_id])
        end
        seen[key] = row
        rows << row
      end
      document.fetch(:sources).each do |source|
        links << source_row(document, source)
      end
    end
    Result.new(
      documents_csv: csv(DOCUMENT_COLUMNS, rows.map { |row| serialize_document(row) }),
      sources_csv: csv(SOURCE_COLUMNS, links.sort_by { |row| row.values_at(:piece_id, :source_id).map(&:to_s) }
        .map { |row| serialize_source(row) })
    )
  end

  def self.from_records(records:)
    raise Invalid.new(:missing_records) unless records.is_a?(Array) && records.any?

    documents = records.map do |record|
      case record
      when Order then order_document(record)
      when DeliveryNote then delivery_note_document(record)
      when InvoiceDraftVersion then preparation_document(record)
      else raise Invalid.new(:unsupported_record)
      end
    end
    call(documents:)
  end
  private_class_method :from_records

  def self.authorized_call(actor:, records:, reason:)
    raise Invalid.new(:formal_authorization_required)
  end

  private_class_method :call

  def self.validate_commercial_summary!(summary:)
    items = summary.fetch("items")
    return unless items.any? { |item| item.dig("price_rule", "fiscal").present? }

    fiscal_data(items:, fee_cents: summary.fetch("fee_cents"), fee_price_basis: summary["fee_price_basis"],
      subtotal_cents: summary.fetch("subtotal_cents"), total_cents: summary.fetch("total_cents"),
      piece_id: summary["cart_id"])
    nil
  rescue KeyError
    raise Invalid.new(:incomplete_source)
  end

  def self.confirmation(summary:)
    items = summary.fetch("items")
    data = fiscal_data(items:, fee_cents: summary.fetch("fee_cents"), fee_price_basis: summary["fee_price_basis"],
      subtotal_cents: summary.fetch("subtotal_cents"), total_cents: summary.fetch("total_cents"),
      piece_id: summary["cart_id"])
    {
      "version" => 1, "calculation_version" => 1, "currency" => "EUR",
      "items" => items.map do |item|
        item.slice("product_id", "quantity", "unit_price_cents", "line_total_cents", "price_basis",
          "tax_rate_percent", "tax_treatment", "tax_legal_reference")
          .merge("fiscal" => item.fetch("price_rule").fetch("fiscal"))
      end,
      "fee_cents" => summary.fetch("fee_cents"), "fee_price_basis" => summary["fee_price_basis"],
      "rates" => data.fetch(:rates).map do |row|
        row.stringify_keys.merge("tax_rate_percent" => row.fetch(:tax_rate_percent).to_s("F"))
      end,
      "total_ht_cents" => data.fetch(:calculation).fetch(:totals).fetch(:base_cents),
      "tax_cents" => data.fetch(:calculation).fetch(:totals).fetch(:tax_cents),
      "total_ttc_cents" => data.fetch(:calculation).fetch(:totals).fetch(:total_cents)
    }
  rescue KeyError
    raise Invalid.new(:incomplete_source)
  end

  def self.document_row(document, rate)
    {
      issuer_id: document.fetch(:issuer_id), client_id: document.fetch(:client_id),
      type_piece: document.fetch(:type_piece), piece_id: document.fetch(:piece_id),
      piece_number: document[:piece_number], version: document.fetch(:version),
      status: document.fetch(:status), origin_id: document[:origin_id],
      issue_date: document[:issue_date], due_date: document[:due_date],
      delivery_date: document[:delivery_date], period_start: document[:period_start],
      period_end: document[:period_end], currency: document.fetch(:currency),
      tax_rate_percent: rate.fetch(:tax_rate_percent),
      products_ht_cents: rate.fetch(:products_ht_cents),
      discount_ht_cents: rate[:discount_ht_cents],
      fee_ht_cents: rate.fetch(:fee_ht_cents), total_ht_cents: rate.fetch(:total_ht_cents),
      tax_cents: rate.fetch(:tax_cents), total_ttc_cents: rate.fetch(:total_ttc_cents)
    }
  end
  private_class_method :document_row

  def self.order_document(order)
    raise Invalid.new(:expurgated_source, order.id) if order.anonymized_at
    items = order.order_items.order(:id).to_a
    validate_order_commercial!(order, items)

    financial_document(
      issuer_id: order.shop_id.to_s, client_id: (order.professional_customer_id || order.user_id).to_s,
      type_piece: "commande", piece_id: order.id.to_s, version: 1, status: order.status,
      delivery_date: order.confirmed_fulfillment_at&.to_date, issue_date: order.created_at.to_date,
      fee_cents: order.fee_cents, fee_price_basis: order.fee_price_basis, items:,
      subtotal_cents: order.subtotal_cents, total_cents: order.total_cents,
      sources: []
    )
  end
  private_class_method :order_document

  def self.delivery_note_document(note)
    raise Invalid.new(:expurgated_source, note.id) if note.anonymized_at
    snapshot = note.snapshot
    order = note.order
    validate_note_commercial!(note, snapshot)
    financial_document(
      issuer_id: note.shop_id.to_s, client_id: note.professional_customer_id.to_s,
      type_piece: "bon_livraison", piece_id: note.id.to_s, version: 1, status: "delivered",
      delivery_date: note.delivered_at.to_date, issue_date: nil,
      fee_cents: snapshot.fetch("fee_cents"), fee_price_basis: snapshot["fee_price_basis"],
      subtotal_cents: snapshot.fetch("subtotal_cents"), total_cents: snapshot.fetch("total_cents"),
      items: snapshot.fetch("items"), sources: [ { type: "commande", id: order.id, date: order.created_at.to_date } ]
    )
  rescue KeyError
    raise Invalid.new(:incomplete_source, note.id)
  end
  private_class_method :delivery_note_document

  def self.preparation_document(version)
    draft = version.invoice_draft.reload
    raise Invalid.new(:abandoned_preparation, version.id) if draft.abandoned?
    raise Invalid.new(:expurgated_source, version.id) if version.redacted_at || draft.professional_customer_id.nil?

    snapshot = version.snapshot
    deliveries = snapshot.fetch("deliveries")
    raise Invalid.new(:incomplete_source, version.id) unless deliveries.is_a?(Array) && deliveries.any?

    source_data = deliveries.map do |delivery|
      content = delivery.fetch("content")
      note = DeliveryNote.find_by(id: delivery.fetch("note_id"), shop_id: version.shop_id)
      raise Invalid.new(:incomplete_source, delivery["note_id"]) unless note
      validate_note_commercial!(note, content)
      data = fiscal_data(fee_cents: content.fetch("fee_cents"), fee_price_basis: content["fee_price_basis"],
        subtotal_cents: content.fetch("subtotal_cents"), total_cents: content.fetch("total_cents"),
        items: content.fetch("items"), piece_id: delivery.fetch("note_id"))
      reconciliation_source(delivery, data)
    end
    if source_data.map { |data| data.fetch(:basis) }.uniq.size > 1
      raise Invalid.new(:mixed_commercial_bases, version.id)
    end
    %w[subtotal_cents fee_cents total_cents].each do |field|
      total = deliveries.sum { |delivery| delivery.fetch("content").fetch(field) }
      raise Invalid.new(:preparation_source_mismatch, version.id) unless snapshot.fetch(field) == total
    end

    reconciled = FiscalPreparationReconciliation.call(sources: source_data.map { |data| data.fetch(:reconciliation) })
    product_totals = source_data.flat_map { |data| data.fetch(:rates) }
      .group_by { |row| row.fetch(:tax_rate_percent) }.transform_values do |rows|
        {
          products_ht_cents: rows.sum { |row| row.fetch(:products_ht_cents) },
          discount_ht_cents: rows.sum { |row| row.fetch(:discount_ht_cents) },
          fee_ht_cents: rows.sum { |row| row.fetch(:fee_ht_cents) }
        }
      end
    report_rates = reconciled.fetch(:rates).map do |row|
      rate = row.fetch(:tax_rate_percent)
      products = product_totals.fetch(rate, { products_ht_cents: 0, discount_ht_cents: 0, fee_ht_cents: 0 })
      total_ht = products.fetch(:products_ht_cents) + products.fetch(:fee_ht_cents)
      {
        tax_rate_percent: rate, products_ht_cents: products.fetch(:products_ht_cents),
        discount_ht_cents: products.fetch(:discount_ht_cents), fee_ht_cents: products.fetch(:fee_ht_cents),
        total_ht_cents: total_ht, tax_cents: row.fetch(:tax_cents), total_ttc_cents: row.fetch(:total_cents)
      }
    end
    month = Date.iso8601(snapshot.fetch("month"))
    {
      issuer_id: version.shop_id.to_s, client_id: draft.professional_customer_id.to_s,
      type_piece: "preparation", piece_id: draft.id.to_s, piece_number: nil, version: version.number,
      status: version.number < draft.version_count ? "replaced" : draft.status, origin_id: nil,
      issue_date: nil, due_date: nil, delivery_date: nil, period_start: month.beginning_of_month,
      period_end: month.end_of_month, currency: reconciled.fetch(:currency), rates: report_rates,
      sources: deliveries.map do |delivery|
        { type: "bon_livraison", id: delivery.fetch("note_id"), date: Date.iso8601(delivery.fetch("delivered_at").first(10)) }
      end
    }
  rescue KeyError, Date::Error
    raise Invalid.new(:incomplete_source, version.id)
  rescue FiscalPreparationReconciliation::Invalid, FiscalPreparationReconciliation::Mismatch => error
    raise Invalid.new(:preparation_reconciliation, version.id), cause: error
  end
  private_class_method :preparation_document

  def self.financial_document(issuer_id:, client_id:, type_piece:, piece_id:, version:, status:,
      delivery_date:, issue_date:, fee_cents:, fee_price_basis:, subtotal_cents:, total_cents:, items:, sources:)
    raise Invalid.new(:incomplete_source, piece_id) unless items.is_a?(Array) && items.any?

    data = fiscal_data(fee_cents:, fee_price_basis:, subtotal_cents:, total_cents:, items:, piece_id:)
    {
      issuer_id:, client_id:, type_piece:, piece_id:, piece_number: nil, version:, status:, origin_id: nil,
      issue_date:, due_date: nil, delivery_date:, period_start: nil, period_end: nil, currency: "EUR",
      rates: data.fetch(:rates), sources:
    }
  rescue FiscalDocumentTotals::Invalid, FiscalFeeAllocation::Invalid, FiscalTaxTotals::Invalid => error
    raise Invalid.new(error.code, piece_id), cause: error
  end
  private_class_method :financial_document

  def self.fiscal_data(fee_cents:, fee_price_basis:, subtotal_cents:, total_cents:, items:, piece_id:)
    raise Invalid.new(:incomplete_source, piece_id) unless items.is_a?(Array) && items.any?

    entries = items.map { |item| fiscal_entry(item, piece_id) }
    rates = entries.map { |entry| entry.fetch(:tax_rate_percent) }.uniq
    fee_ht_cents = fee_in_ht(fee_cents, fee_price_basis, rates, entries, piece_id)
    calculation = FiscalDocumentTotals.call(entries:, fee_cents: fee_ht_cents)
    basis = validate_commercial_totals!(items:, entries:, fee_cents:, fee_price_basis:, subtotal_cents:, total_cents:,
      calculation:, piece_id:)
    product_totals = entries.group_by { |entry| entry.fetch(:tax_rate_percent) }.transform_values do |rate_entries|
      {
        products_ht_cents: rate_entries.sum { |entry| entry.fetch(:net_ht_cents) },
        discount_ht_cents: rate_entries.sum { |entry| entry.fetch(:discount_amount_cents) }
      }
    end
    fees = calculation.fetch(:allocation).fetch(:rates).index_by { |row| row.fetch(:tax_rate_percent) }
    totals = calculation.fetch(:totals).fetch(:rates).index_by { |row| row.fetch(:tax_rate_percent) }
    report_rates = totals.map do |rate, amounts|
      products = product_totals.fetch(rate, { products_ht_cents: 0, discount_ht_cents: 0 })
      fee = fees.fetch(rate, { fee_ht_cents: 0 }).fetch(:fee_ht_cents)
      total_ht = products.fetch(:products_ht_cents) + fee
      {
        tax_rate_percent: rate, products_ht_cents: products.fetch(:products_ht_cents),
        discount_ht_cents: products.fetch(:discount_ht_cents), fee_ht_cents: fee,
        total_ht_cents: total_ht, tax_cents: amounts.fetch(:tax_cents),
        total_ttc_cents: amounts.fetch(:total_cents)
      }
    end
    { entries:, calculation:, rates: report_rates, basis: }
  rescue FiscalDocumentTotals::Invalid, FiscalFeeAllocation::Invalid, FiscalTaxTotals::Invalid => error
    raise Invalid.new(error.code, piece_id), cause: error
  end
  private_class_method :fiscal_data

  def self.reconciliation_source(delivery, data)
    totals = data.fetch(:calculation).fetch(:totals)
    entries = data.fetch(:entries).map do |entry|
      entry.slice(:net_ht_cents, :tax_rate_percent, :tax_treatment, :tax_legal_reference)
        .transform_keys { |key| key == :net_ht_cents ? :base_cents : key }
    end
    entries.concat(data.fetch(:calculation).fetch(:fee_entries))
    {
      rates: data.fetch(:rates), basis: data.fetch(:basis),
      reconciliation: {
        source_id: delivery.fetch("note_id"), currency: "EUR", entries:,
        totals: {
          base_cents: totals.fetch(:base_cents), tax_cents: totals.fetch(:tax_cents),
          total_cents: totals.fetch(:total_cents),
          rates: totals.fetch(:rates).map do |row|
            { tax_rate_percent: row.fetch(:tax_rate_percent), base_cents: row.fetch(:base_cents),
              tax_cents: row.fetch(:tax_cents), total_cents: row.fetch(:total_cents) }
          end
        }
      }
    }
  rescue KeyError
    raise Invalid.new(:incomplete_source, delivery["note_id"])
  end
  private_class_method :reconciliation_source

  def self.compare_commercial!(source_id, field, expected, actual)
    return if expected == actual

    raise Mismatch.new(source_id:, field:, expected:, actual:)
  end
  private_class_method :compare_commercial!

  def self.validate_order_commercial!(order, items)
    raise Invalid.new(:expurgated_source, order.id) if order.anonymized_at

    summary = order.summary
    raise Invalid.new(:incomplete_source, order.id) unless summary.is_a?(Hash) && summary["items"].is_a?(Array)

    %w[subtotal_cents fee_cents total_cents fee_price_basis].each do |field|
      raise Invalid.new(:incomplete_source, order.id) unless summary.key?(field)
      compare_commercial!(order.id, field, order.public_send(field), summary[field])
    end
    summary_items = summary["items"].index_by { |item| item["product_id"] if item.is_a?(Hash) }
    unless summary_items.size == items.size && summary["items"].size == items.size
      raise Invalid.new(:incomplete_source, order.id)
    end
    items.each do |item|
      frozen = summary_items[item.product_id]
      raise Invalid.new(:incomplete_source, order.id) unless frozen.is_a?(Hash)

      %w[unit_price_cents line_total_cents price_basis tax_treatment tax_legal_reference price_rule].each do |field|
        raise Invalid.new(:incomplete_source, order.id) unless frozen.key?(field)
        compare_commercial!(order.id, field, item.public_send(field), frozen[field])
      end
      compare_commercial!(order.id, :quantity, item.quantity, BigDecimal(frozen.fetch("quantity")))
      stored_rate = frozen["tax_rate_percent"]
      compare_commercial!(order.id, :tax_rate_percent, item.tax_rate_percent,
        stored_rate.nil? ? nil : BigDecimal(stored_rate))
    end
  rescue KeyError, TypeError, ArgumentError => error
    raise if error.is_a?(Invalid)

    raise Invalid.new(:incomplete_source, order.id), cause: error
  end
  private_class_method :validate_order_commercial!

  def self.validate_note_commercial!(note, content)
    raise Invalid.new(:expurgated_source, note.id) if note.anonymized_at || note.order.anonymized_at
    raise Invalid.new(:incomplete_source, note.id) unless content.is_a?(Hash) && note.snapshot.is_a?(Hash)

    fields = %w[items subtotal_cents fee_cents fee_price_basis total_cents]
    fields.each do |field|
      raise Invalid.new(:incomplete_source, note.id) unless note.snapshot.key?(field) && content.key?(field)
      compare_commercial!(note.id, field, note.snapshot[field], content[field])
    end
    order = note.order
    items = order.order_items.order(:id).to_a
    validate_order_commercial!(order, items)
    %w[subtotal_cents fee_cents fee_price_basis total_cents].each do |field|
      compare_commercial!(note.id, field, order.public_send(field), content[field])
    end
    note_items = content["items"]
    raise Invalid.new(:incomplete_source, note.id) unless note_items.is_a?(Array) && note_items.size == items.size

    indexed = note_items.index_by { |item| item["id"] if item.is_a?(Hash) }
    raise Invalid.new(:incomplete_source, note.id) unless indexed.size == items.size

    items.each do |item|
      frozen = indexed[item.id]
      raise Invalid.new(:incomplete_source, note.id) unless frozen.is_a?(Hash)
      %w[unit_price_cents line_total_cents price_basis tax_treatment tax_legal_reference price_rule].each do |field|
        raise Invalid.new(:incomplete_source, note.id) unless frozen.key?(field)
        compare_commercial!(note.id, field, item.public_send(field), frozen[field])
      end
      compare_commercial!(note.id, :quantity, item.quantity, BigDecimal(frozen.fetch("quantity")))
      rate = frozen["tax_rate_percent"]
      compare_commercial!(note.id, :tax_rate_percent, item.tax_rate_percent, rate.nil? ? nil : BigDecimal(rate))
    end
  rescue KeyError, TypeError, ArgumentError => error
    raise if error.is_a?(Invalid)

    raise Invalid.new(:incomplete_source, note.id), cause: error
  end
  private_class_method :validate_note_commercial!

  def self.validate_commercial_totals!(items:, entries:, fee_cents:, fee_price_basis:, subtotal_cents:, total_cents:,
      calculation:, piece_id:)
    amounts = items.map do |item|
      item.is_a?(Hash) ? [ item["line_total_cents"], item["price_basis"] ] : [ item.line_total_cents, item.price_basis ]
    end
    unless amounts.all? { |amount, basis| amount.is_a?(Integer) && amount >= 0 && %w[ht ttc].include?(basis) } &&
        fee_cents.is_a?(Integer) && fee_cents >= 0 && subtotal_cents.is_a?(Integer) && total_cents.is_a?(Integer)
      raise Invalid.new(:incomplete_source, piece_id)
    end
    compare_commercial!(piece_id, :subtotal_cents, amounts.sum(&:first), subtotal_cents)
    compare_commercial!(piece_id, :total_cents, subtotal_cents + fee_cents, total_cents)
    bases = amounts.filter_map { |amount, basis| basis if amount.positive? }
    bases << fee_price_basis if fee_cents.positive?
    raise Invalid.new(:mixed_commercial_bases, piece_id) if bases.uniq.size > 1
    basis = bases.first || amounts.first.last
    if basis == "ttc"
      agreed = Hash.new(0)
      amounts.zip(entries).each { |(amount, _), entry| agreed[entry.fetch(:tax_rate_percent)] += amount }
      agreed[entries.first.fetch(:tax_rate_percent)] += fee_cents if fee_cents.positive?
      calculation.fetch(:totals).fetch(:rates).each do |row|
        compare_commercial!(piece_id, :fiscal_total_cents, agreed.fetch(row.fetch(:tax_rate_percent), 0),
          row.fetch(:total_cents))
      end
    end
    expected = calculation.fetch(:totals).fetch(basis == "ht" ? :base_cents : :total_cents)
    compare_commercial!(piece_id, :fiscal_total_cents, total_cents, expected)
    basis
  end
  private_class_method :validate_commercial_totals!

  def self.fiscal_entry(item, piece_id)
    item = item.stringify_keys if item.is_a?(Hash)
    rule = item.respond_to?(:price_rule) ? item.price_rule : item.fetch("price_rule", {})
    fiscal = rule["fiscal"]
    raise Invalid.new(:incomplete_tax_snapshot, piece_id) unless fiscal.is_a?(Hash)

    price = item.respond_to?(:unit_price_cents) ? item.unit_price_cents : item.fetch("unit_price_cents")
    line_total = item.respond_to?(:line_total_cents) ? item.line_total_cents : item.fetch("line_total_cents")
    quantity = item.respond_to?(:quantity) ? item.quantity : item.fetch("quantity")
    basis = item.respond_to?(:price_basis) ? item.price_basis : item["price_basis"]
    rate_value = item.respond_to?(:tax_rate_percent) ? item.tax_rate_percent : item["tax_rate_percent"]
    rate = case rate_value
    when BigDecimal then rate_value
    when String then BigDecimal(rate_value)
    else nil
    end
    treatment = item.respond_to?(:tax_treatment) ? item.tax_treatment : item["tax_treatment"]
    reference = item.respond_to?(:tax_legal_reference) ? item.tax_legal_reference : item["tax_legal_reference"]
    raise Invalid.new(:incomplete_tax_snapshot, piece_id) unless fiscal["price_basis"] == basis &&
      fiscal["version"] == 1 && fiscal["price_cents"] == price && rate && fiscal["tax_rate_percent"] == rate.to_s("F") &&
      fiscal["tax_treatment"] == treatment && fiscal["tax_legal_reference"] == reference

    percent = fiscal["discount_percent"].present? ? BigDecimal(fiscal.fetch("discount_percent")) : nil
    ProductPricing.fiscal_snapshot(price_cents: price, price_basis: basis,
      gross_unit_ht_cents: fiscal["gross_unit_ht_cents"], discount_unit_ht_cents: fiscal["discount_unit_ht_cents"],
      discount_percent: percent, tax_rate_percent: rate, tax_treatment: treatment, tax_legal_reference: reference)
    net_ht = ProductPricing.fiscal_line_net_ht_cents(unit_price_cents: price, line_total_cents: line_total,
      quantity:, fiscal_snapshot: fiscal, tax_rate_percent: rate, tax_treatment: treatment,
      tax_legal_reference: reference)
    compare_commercial!(piece_id, :line_total_cents,
      ProductPricing.line_total_cents(price_cents: price, quantity:), line_total)
    gross_unit = fiscal.fetch("gross_unit_ht_cents")
    gross_total = ProductPricing.line_total_cents(price_cents: gross_unit, quantity:)
    unit_discount = if fiscal["discount_unit_ht_cents"]
      fiscal.fetch("discount_unit_ht_cents")
    elsif percent
      (BigDecimal(gross_unit) * percent / 100).round(0, BigDecimal::ROUND_HALF_UP).to_i
    else
      0
    end
    discount_total = ProductPricing.line_total_cents(price_cents: unit_discount, quantity:)
    raise Invalid.new(:inconsistent_discount_snapshot, piece_id) unless gross_total - discount_total == net_ht

    {
      source_id: item.respond_to?(:id) ? item.id : (item["id"] || item["product_id"]), quantity: quantity.to_s,
      net_ht_cents: net_ht, gross_ht_cents: gross_total, gross_unit_ht_cents: gross_unit,
      discount_amount_cents: discount_total, discount_percent: percent, tax_rate_percent: rate,
      tax_treatment: treatment, tax_legal_reference: reference
    }
  rescue Invalid
    raise
  rescue ArgumentError, KeyError, FiscalTtcConversion::Unreconstructible => error
    raise Invalid.new(:incomplete_tax_snapshot, piece_id), cause: error
  end
  private_class_method :fiscal_entry

  def self.fee_in_ht(fee_cents, basis, rates, entries, piece_id)
    raise Invalid.new(:invalid_fee, piece_id) unless fee_cents.is_a?(Integer) && fee_cents >= 0
    return 0 if fee_cents.zero?
    raise Invalid.new(:missing_fee_basis, piece_id) unless %w[ht ttc].include?(basis)
    return fee_cents if basis == "ht"
    raise Invalid.new(:fee_ttc_multiple_rates_requires_split, piece_id) unless rates.one?

    rate = rates.sole
    return fee_cents if rate.zero?

    treatment = entries.find { |entry| entry.fetch(:tax_rate_percent) == rate }.fetch(:tax_treatment)
    reference = entries.find { |entry| entry.fetch(:tax_rate_percent) == rate }.fetch(:tax_legal_reference)
    FiscalTtcConversion.call(amount_cents: fee_cents, tax_rate_percent: rate,
      tax_treatment: treatment, tax_legal_reference: reference).fetch(:base_cents)
  rescue FiscalTtcConversion::Invalid, FiscalTtcConversion::Unreconstructible => error
    raise Invalid.new(:unreconstructible_ttc_fee, piece_id), cause: error
  end
  private_class_method :fee_in_ht

  def self.source_row(document, source)
    {
      issuer_id: document.fetch(:issuer_id), type_piece: document.fetch(:type_piece),
      piece_id: document.fetch(:piece_id), version: document.fetch(:version),
      source_type: source.fetch(:type), source_id: source.fetch(:id), source_date: source[:date]
    }
  end
  private_class_method :source_row

  def self.validate_document!(document)
    raise Invalid.new(:invalid_document) unless document.is_a?(Hash)
    TEXT_FIELDS.each do |field|
      value = document[field]
      next if field.in?(%i[piece_number origin_id]) && value.nil?
      raise Invalid.new(:missing_identity, document[:piece_id]) unless value.is_a?(String) && value.present?
    end
    raise Invalid.new(:unsupported_document_type, document[:piece_id]) unless document[:type_piece].in?(DOCUMENT_TYPES)
    raise Invalid.new(:invalid_version, document[:piece_id]) unless document[:version].is_a?(Integer) && document[:version].positive?
    raise Invalid.new(:invalid_rates, document[:piece_id]) unless document[:rates].is_a?(Array) && document[:rates].any?
    if document[:type_piece] == "avoir"
      raise Invalid.new(:missing_origin, document[:piece_id]) unless document[:origin_id].is_a?(String) && document[:origin_id].present?
      raise Invalid.new(:invalid_credit_sign, document[:piece_id]) unless document[:rates].all? do |rate|
        rate.is_a?(Hash) && AMOUNT_FIELDS.all? { |field| rate[field].nil? || rate[field].is_a?(Integer) && rate[field] <= 0 }
      end
    end
    DATE_FIELDS.each do |field|
      value = document[field]
      next if value.nil?
      raise Invalid.new(:invalid_date, document[:piece_id]) unless value.is_a?(Date)
    end
    raise Invalid.new(:invalid_currency, document[:piece_id]) unless document[:currency].match?(/\A[A-Z]{3}\z/)
    raise Invalid.new(:invalid_sources, document[:piece_id]) unless document[:sources].is_a?(Array)
    rates = document[:rates].map { |rate| rate.is_a?(Hash) ? rate[:tax_rate_percent] : nil }
    raise Invalid.new(:duplicate_rate, document[:piece_id]) unless rates.uniq.size == rates.size
    document[:rates].each { |rate| validate_rate!(rate, document[:piece_id]) }
    document[:sources].each { |source| validate_source!(source, document[:piece_id]) }
  end
  private_class_method :validate_document!

  def self.validate_rate!(rate, piece_id)
    raise Invalid.new(:invalid_rate, piece_id) unless rate.is_a?(Hash) && FiscalRate.valid?(rate[:tax_rate_percent])
    AMOUNT_FIELDS.each do |field|
      value = rate[field]
      next if field == :discount_ht_cents && value.nil?
      raise Invalid.new(:invalid_amount, piece_id) unless value.is_a?(Integer)
    end
    expected_tax = (BigDecimal(rate[:total_ht_cents]) * rate[:tax_rate_percent] / 100)
      .round(0, BigDecimal::ROUND_HALF_UP).to_i
    unless rate[:total_ht_cents] == rate[:products_ht_cents] + rate[:fee_ht_cents] &&
        rate[:tax_cents] == expected_tax &&
        rate[:total_ttc_cents] == rate[:total_ht_cents] + rate[:tax_cents]
      raise Invalid.new(:inconsistent_totals, piece_id)
    end
  end
  private_class_method :validate_rate!

  def self.validate_source!(source, piece_id)
    valid_id = source.is_a?(Hash) &&
      ((source[:id].is_a?(Integer) && source[:id].positive?) || (source[:id].is_a?(String) && source[:id].present?))
    raise Invalid.new(:invalid_source, piece_id) unless valid_id &&
      source[:type].is_a?(String) && source[:type].present? &&
      (source[:date].nil? || source[:date].is_a?(Date))
  end
  private_class_method :validate_source!

  def self.serialize_document(row)
    DOCUMENT_ROW_FIELDS.map do |field|
      value = row.fetch(field)
      if field == :version
        value.to_s
      elsif field == :tax_rate_percent
        decimal(value)
      elsif AMOUNT_FIELDS.include?(field)
        value.nil? ? "" : money(value)
      elsif DATE_FIELDS.include?(field)
        value&.iso8601 || ""
      elsif field.in?(%i[issuer_id client_id piece_id piece_number origin_id])
        value.nil? ? "" : identifier_cell(value)
      elsif field == :currency
        value
      else
        value.nil? ? "" : text_cell(value)
      end
    end
  end
  private_class_method :serialize_document

  def self.serialize_source(row)
    row.values_at(:issuer_id, :type_piece, :piece_id, :version, :source_type, :source_id, :source_date).map do |value|
      case value
      when Date then value.iso8601
      when nil then ""
      else text_cell(value)
      end
    end.tap do |values|
      values[0] = identifier_cell(row.fetch(:issuer_id))
      values[2] = identifier_cell(row.fetch(:piece_id))
      values[5] = identifier_cell(row.fetch(:source_id))
      values[3] = row.fetch(:version).to_s
    end
  end
  private_class_method :serialize_source

  def self.csv(columns, rows)
    CSV.generate(col_sep: ";", row_sep: "\r\n", encoding: Encoding::UTF_8) do |output|
      output << columns
      rows.each { |row| output << row }
    end
  end
  private_class_method :csv

  def self.money(cents)
    sign = cents.negative? ? "-" : ""
    value = cents.abs
    format("%s%d,%02d", sign, value / 100, value % 100)
  end
  private_class_method :money

  def self.decimal(value)
    value.to_s("F").sub(/(\.\d*?)0+\z/, '\1').sub(/\.\z/, "").tr(".", ",")
  end
  private_class_method :decimal

  def self.text_cell(value)
    text = value.to_s
    text.match?(/\A[\s\u0000-\u001f]*[=+\-@]/) ? "'#{text}" : text
  end
  private_class_method :text_cell

  def self.identifier_cell(value)
    "'#{value}"
  end
  private_class_method :identifier_cell
end
