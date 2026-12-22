require "bigdecimal"

class BillingDocumentPdf
  class FeatureDisabled < StandardError; end
  class UnsupportedCharacter < StandardError; end
  class RowTooLarge < StandardError; end

  class MissingData < StandardError
    attr_reader :fields

    def initialize(fields)
      @fields = fields.freeze
      super("Missing or ambiguous billing PDF data: #{fields.join(', ')}")
    end
  end

  Result = Data.define(:pdf, :warnings)
  WARNINGS = %i[issuer_address_unverified billing_address_unverified legal_mentions_unverified].freeze
  NO_DISCOUNT = "—".freeze
  TEST_ONLY_RENDER_MODES = %i[definitive_test_candidate definitive_test_unmarked_candidate].freeze
  PRODUCTION_RENDER_MODES = %i[definitive_original].freeze
  RENDER_MODES = {
    specimen: { label: "billing_pdf.specimen", page: "billing_pdf.page" },
    synthetic_original: { label: "billing_pdf.synthetic_original", page: "billing_pdf.synthetic_original_page" },
    definitive_test_candidate: {
      label: "billing_pdf.definitive_test_candidate", page: "billing_pdf.definitive_test_candidate_page"
    },
    definitive_test_unmarked_candidate: {
      label: nil, page: "billing_pdf.definitive_test_unmarked_page", include_draft_notices: false
    },
    definitive_original: {
      label: nil, page: "billing_pdf.definitive_original_page", include_draft_notices: false
    }
  }.freeze

  def self.render(document:)
    render_document(document:, render_mode: :specimen)
  end

  def self.render_synthetic_original(document:)
    raise FeatureDisabled unless Rails.env.test? && ENV["BILLING_ISOLATED_TEST"] == "1"

    render_document(document:, render_mode: :synthetic_original)
  end

  def self.render_test_definitive_candidate(document:)
    require_definitive_test_guard!

    render_document(document:, render_mode: :definitive_test_candidate)
  end

  def self.render_test_unmarked_candidate(document:)
    require_definitive_test_guard!

    render_document(document:, render_mode: :definitive_test_unmarked_candidate)
  end

  def self.render_definitive_original(document:)
    raise FeatureDisabled if Rails.env.test? || !BillingFeature.enabled?

    render_document(document:, render_mode: :definitive_original)
  end

  def self.render_document(document:, render_mode:)
    require_definitive_test_guard! if TEST_ONLY_RENDER_MODES.include?(render_mode)
    if PRODUCTION_RENDER_MODES.include?(render_mode) && (Rails.env.test? || !BillingFeature.enabled?)
      raise FeatureDisabled
    end
    raise FeatureDisabled unless BillingFeature.enabled?
    raise ArgumentError unless RENDER_MODES.key?(render_mode)
    raise ArgumentError, "A persisted billing document is required" unless document.is_a?(BillingDocument) && document.persisted?
    raise Pundit::NotAuthorizedError unless Current.user && Current.session && ActsAsTenant.current_tenant

    document = authorized_document(document.id)
    invoice = document.kind == "invoice" ? document : document.original_invoice
    raise MissingData, [ :original_invoice ] unless invoice&.invoice_draft

    InvoiceDraftAccessLock.read(draft: invoice.invoice_draft) do
      raise FeatureDisabled unless BillingFeature.enabled?

      document = authorized_document(document.id)
      invoice = document.kind == "invoice" ? document : document.original_invoice
      new(document:, invoice:, render_mode:).render
    end
  end
  private_class_method :render_document

  def self.require_definitive_test_guard!
    raise FeatureDisabled unless Rails.env.test? && ENV["BILLING_ISOLATED_TEST"] == "1" &&
      ENV["BILLING_DEFINITIVE_ORIGINAL_TEST"] == "1"
  end
  private_class_method :require_definitive_test_guard!

  def self.authorized_document(id)
    BillingDocumentPolicy::Scope.new(Current.user, BillingDocument).resolve
      .includes(original_invoice: :invoice_draft).find(id)
  end
  private_class_method :authorized_document

  def initialize(document:, invoice:, render_mode: :specimen)
    @document = document
    @invoice = invoice
    @render_mode = render_mode
  end
  private_class_method :new

  def render
    validate_required_data!
    render_mode = RENDER_MODES.fetch(@render_mode)
    label = I18n.t(render_mode.fetch(:label)) if render_mode.fetch(:label)
    title = @document.kind == "invoice" ? "invoice" : "credit"
    continuation = I18n.t("billing_pdf.continuation",
      document: I18n.t("billing_pdf.#{title}", number: @document.number),
      issuer: @document.legal_snapshot.fetch("issuer").fetch("name"), customer: @customer_name)
    document_title = label || I18n.t("billing_pdf.#{title}", number: @document.number)
    include_draft_notices = render_mode.fetch(:include_draft_notices, true)
    build_pdf(label: document_title, top_margin: 94)
    header_entries = []
    header_entries << [ label, :bold, 12 ] if label
    if include_draft_notices
      header_entries.concat([ [ I18n.t("billing_pdf.incomplete"), :normal, 8 ],
        [ I18n.t("billing_pdf.no_transmission"), :normal, 8 ] ])
    end
    header_entries << [ continuation, :normal, 8 ]
    header_height = header_entries.sum do |value, style, size|
      validate_text!(value, style:)
      height = nil
      @pdf.font("Document", style:) { height = @pdf.height_of(value, width: @pdf.bounds.width, size:) }
      height
    end
    top_margin = [ 94, (header_height + 32).ceil ].max
    raise RowTooLarge if top_margin > @pdf.page.dimensions[3] - 140

    build_pdf(label: document_title, top_margin:) if top_margin > 94
    @pdf.repeat(:all, dynamic: true) do
      @pdf.bounding_box([ 0, @pdf.bounds.top + top_margin - 26 ], width: @pdf.bounds.width, height: top_margin - 26) do
        text(label, style: :bold, size: 12) if label
        if include_draft_notices
          text(I18n.t("billing_pdf.incomplete"), size: 8)
          text(I18n.t("billing_pdf.no_transmission"), size: 8)
        end
        text(continuation, size: 8) if @pdf.page_number > 1
      end
    end

    render_parties
    @pdf.move_down(8)
    text(I18n.t("billing_pdf.#{title}", number: @document.number), style: :bold, size: 16)
    text(I18n.t("billing_pdf.issue_date", date: I18n.l(@document.issued_on)))
    if @document.kind == "credit"
      text(I18n.t("billing_pdf.original_invoice", number: @invoice.number))
      text(I18n.t("billing_pdf.original_issue_date", date: I18n.l(@invoice.issued_on)))
    end
    @pdf.move_down(10)

    rows_by_note.each do |note_id, rows|
      @current_note_id = note_id
      @table_widths = table_widths(rows)
      ensure_space!(55)
      text(I18n.t("billing_pdf.delivery_note", id: note_id), style: :bold)
      if @document.legal_snapshot
        delivery = @document.legal_snapshot.fetch("operation").fetch("deliveries").find { |entry| entry.fetch("note_id") == note_id }
        raise MissingData, [ :delivery ] unless delivery

        delivery_date = I18n.l(Time.iso8601(delivery.fetch("delivered_at")).in_time_zone("Paris").to_date)
        text(I18n.t("billing_pdf.delivered_on", date: delivery_date))
        text("#{I18n.t('billing_pdf.delivery_address')} : #{delivery.fetch('address')}")
        delivery.fetch("purchase_order_references").each do |reference|
          text("#{I18n.t('billing_pdf.purchase_order_reference')} : #{reference}")
        end
        if @document.legal_snapshot["version"] == 5
          deadline = @document.legal_snapshot.dig("payment", "fresh_produce", "deadlines")
            .find { |entry| entry["note_id"] == note_id }
          raise MissingData, [ :fresh_produce_deadline ] unless deadline

          text(I18n.t("billing_pdf.original_invoice_deadlines")) if @document.kind == "credit"
          issued_on = Date.iso8601(@document.legal_snapshot.dig("payment", "fresh_produce", "issued_on"))
          legal_due_on = Date.iso8601(deadline.fetch("legal_due_on"))
          text(I18n.t("billing_pdf.initial_legal_due_on", date: I18n.l(legal_due_on)))
          text(I18n.t("billing_pdf.legal_deadline_before_issuance")) if legal_due_on < issued_on
          if deadline["contract_due_on"]
            contract_due_on = Date.iso8601(deadline["contract_due_on"])
            text(I18n.t("billing_pdf.initial_contract_due_on", date: I18n.l(contract_due_on)))
            if contract_due_on < issued_on
              text(I18n.t("billing_pdf.contract_deadline_before_issuance"))
              if legal_due_on >= issued_on
                text(I18n.t("billing_pdf.legal_deadline_not_exceeded"))
              end
            end
          end
          if deadline["initial_due_on"] != deadline["legal_due_on"]
            text(I18n.t("billing_pdf.initial_due_on", date: I18n.l(Date.iso8601(deadline.fetch("initial_due_on")))))
          end
        end
      end
      table_header
      rows.each do |row|
        if @document.legal_snapshot["version"] == 5
          row = [ "#{row.first}\n#{I18n.t('billing_pdf.delivered_on', date: delivery_date)}", *row.drop(1) ]
        end
        render_row(row)
      end
      @pdf.move_down(6)
    end
    render_summary
    @pdf.number_pages(I18n.t(render_mode.fetch(:page)), at: [ 0, -25 ], width: @pdf.bounds.width, align: :right, size: 8)
    Result.new(pdf: @pdf.render, warnings: WARNINGS)
  end

  private
    def build_pdf(label:, top_margin:)
      @pdf = Prawn::Document.new(page_size: "A4", margin: [ top_margin, 40, 60, 40 ],
        info: { Title: label, CreationDate: @document.created_at })
      @pdf.font_families.update("Document" => {
        normal: Rails.root.join("vendor/fonts/DejaVuSans.ttf").to_s,
        bold: Rails.root.join("vendor/fonts/DejaVuSans-Bold.ttf").to_s
      })
      @pdf.font("Document", size: 9)
    end

    def validate_required_data!
      missing = []
      missing << :issue_date unless @document.issued_on.is_a?(Date)
      missing << :document_number unless @document.number.is_a?(Integer) && @document.number.positive?
      missing << :original_invoice unless @invoice&.kind == "invoice" && @invoice.number.is_a?(Integer) && @invoice.number.positive?
      issuer = @document.issuer_snapshot
      missing << :issuer_reference unless issuer.is_a?(Hash) && issuer["legal_reference"].is_a?(String) && issuer["legal_reference"].present?
      identity = issuer.is_a?(Hash) && issuer["legal_identity"]
      missing << :issuer_name unless identity.is_a?(Hash) && identity["name"].is_a?(String) && identity["name"].present?
      legal = @document.legal_snapshot
      missing << :legal_snapshot unless legal.is_a?(Hash) && [ 3, 4, 5 ].include?(legal["version"])
      if legal.is_a?(Hash) && [ 3, 4, 5 ].include?(legal["version"])
        missing << :legal_issuer unless legal_fields_present?(legal["issuer"], BillingLegalSnapshot::ISSUER_FIELDS.map(&:to_s))
        missing << :legal_customer unless legal_fields_present?(legal["customer"], %w[name address siren billing_address])
        operation = legal["operation"]
        unless operation.is_a?(Hash) && %w[goods services mixed].include?(operation["category"]) &&
            operation["domestic"] == true && [ true, false ].include?(operation["vat_on_debits"]) &&
            operation["deliveries"].is_a?(Array) && operation["deliveries"].any? &&
            operation["deliveries"].all? { |delivery| valid_legal_delivery?(delivery) }
          missing << :legal_operation
        end
        payment = legal["payment"]
        unless payment.is_a?(Hash) && payment["due_on"].is_a?(String) &&
            payment["deadlines"].is_a?(Array) && payment["deadlines"].any? &&
            payment["discount"].is_a?(Hash) && payment["late_penalty"].is_a?(Hash) &&
            payment["recovery_indemnity_cents"] == 4000
          missing << :legal_payment
        end
        if legal["version"] == 5 && !valid_fresh_produce?(payment, operation)
          missing << :fresh_produce
        end
        missing << :exemption_confirmations unless legal["exemption_confirmations"].is_a?(Array)
        if [ 4, 5 ].include?(legal["version"])
          declarations = legal["declarations"]
          gaec = declarations.is_a?(Hash) && declarations["gaec"]
          unless operation.is_a?(Hash) && operation["category"] == "goods" && operation["vat_on_debits"] == false &&
              declarations.is_a?(Hash) && declarations["transaction"] == "french_domestic_non_reverse_charge" &&
              (declarations["customer_vat_number"].nil? || legal_fields_present?(declarations, %w[customer_vat_number])) &&
              gaec.is_a?(Hash) && (gaec == { "status" => "not_gaec" } ||
                gaec["status"] == "approved" && gaec["confirmed"] == true &&
                  %w[fixed variable].include?(gaec["capital_nature"]))
            missing << :legal_declarations
          end
          if @document.kind == "credit" && !%w[original_invoice next_invoice refund].include?(legal["credit_intention"])
            missing << :credit_intention
          end
        end
      end
      if @document.kind == "credit"
        missing << :original_issue_date unless @invoice&.issued_on.is_a?(Date)
        original_legal = @invoice&.legal_snapshot
        missing << :original_legal_snapshot unless original_legal.is_a?(Hash) && [ 3, 4, 5 ].include?(original_legal["version"])
        missing << :after_reduction unless valid_after_reduction?
      end
      deliveries = @invoice&.snapshot&.dig("deliveries")
      names = if deliveries.is_a?(Array) && deliveries.any?
        deliveries.map { |delivery| delivery.dig("content", "professional", "name") }
      else
        []
      end
      if names.empty? || names.any? { |name| !name.is_a?(String) || name.blank? } || names.uniq.size != 1
        missing << :customer_name
      else
        @customer_name = names.first
      end
      raise MissingData, missing if missing.any?
    end

    def valid_fresh_produce?(payment, operation)
      fresh = payment.is_a?(Hash) && payment["fresh_produce"]
      return false unless fresh.is_a?(Hash) && [ true, false ].include?(fresh["payable_on_receipt"]) &&
        fresh["deadlines"].is_a?(Array) && operation.is_a?(Hash) && operation["deliveries"].is_a?(Array)
      return false unless fresh["issued_on"].is_a?(String) && fresh["issued_on"].match?(/\A\d{4}-\d{2}-\d{2}\z/) &&
        Date.iso8601(fresh["issued_on"])

      deadlines = fresh["deadlines"]
      return false unless deadlines.all? do |entry|
        entry.is_a?(Hash) && entry["note_id"].is_a?(Integer) &&
          %w[legal_due_on initial_due_on].all? do |key|
            value = entry[key]
            value.is_a?(String) && value.match?(/\A\d{4}-\d{2}-\d{2}\z/) && Date.iso8601(value)
          end && (entry["contract_due_on"].nil? || (
            entry["contract_due_on"].is_a?(String) && entry["contract_due_on"].match?(/\A\d{4}-\d{2}-\d{2}\z/) &&
            Date.iso8601(entry["contract_due_on"])
          ))
      end

      ids = deadlines.map { |entry| entry["note_id"] }
      delivery_ids = operation["deliveries"].map { |entry| entry.is_a?(Hash) && entry["note_id"] }
      delivery_ids.all? { |id| id.is_a?(Integer) && id.positive? } &&
        ids.any? && ids.uniq.size == ids.size && ids.sort == delivery_ids.sort
    rescue Date::Error, ArgumentError
      false
    end

    def valid_after_reduction?
      fiscal = @document.fiscal_snapshot
      original_fiscal = @invoice&.fiscal_snapshot
      return false unless fiscal.is_a?(Hash) && fiscal["after_reduction"].is_a?(Hash) &&
        original_fiscal.is_a?(Hash) && original_fiscal["totals"].is_a?(Hash)

      rates = fiscal["after_reduction"]["rates"]
      original_rates = original_fiscal["totals"]["rates"]
      return false unless rates.is_a?(Array) && original_rates.is_a?(Array) && rates.any?
      return false unless rates.all? do |rate|
        rate.is_a?(Hash) && rate["tax_rate_percent"].is_a?(String) &&
          %w[base_cents tax_cents].all? { |key| rate[key].is_a?(Integer) && rate[key] >= 0 }
      end
      return false unless original_rates.all? { |rate| rate.is_a?(Hash) && rate["tax_rate_percent"].is_a?(String) }

      names = rates.map { |rate| rate["tax_rate_percent"] }
      originals = original_rates.map { |rate| rate["tax_rate_percent"] }
      names.uniq == names && names.sort == originals.sort
    end

    def legal_fields_present?(value, fields)
      value.is_a?(Hash) && fields.all? do |key|
        value[key].is_a?(String) && value[key].valid_encoding? && value[key].present?
      end
    end

    def valid_legal_delivery?(delivery)
      return false unless delivery.is_a?(Hash) && delivery["note_id"].is_a?(Integer) && delivery["note_id"].positive? &&
        legal_fields_present?(delivery, %w[address delivered_at]) && delivery.key?("fee")

      references = delivery["purchase_order_references"]
      return false unless references.is_a?(Array) &&
        references.all? { |reference| reference.is_a?(String) && reference.valid_encoding? && reference.present? }

      delivery["purchase_order_status"] == "none" && references.empty? ||
        delivery["purchase_order_status"] == "present" && references.any?
    end

    def render_parties
      issuer = @document.legal_snapshot.fetch("issuer")
      customer = @document.legal_snapshot.fetch("customer")
      issuer_name = @document.issuer_snapshot.fetch("legal_identity").fetch("name")
      gaec = [ 4, 5 ].include?(@document.legal_snapshot["version"]) && @document.legal_snapshot.dig("declarations", "gaec", "status") == "approved"
      if gaec && !issuer_name.match?(/\bGAEC\b|groupement agricole d['’]exploitation en commun/i)
        issuer_name = "#{issuer_name} — GAEC"
      end
      left = [
        [ issuer_name, :bold, 12 ],
        [ "#{I18n.t('billing_pdf.issuer_reference')} : #{@document.issuer_snapshot.fetch('legal_reference')}", :normal, 9 ],
        [ issuer.fetch("address"), :normal, 9 ]
      ]
      if issuer["billing_address"] != issuer["address"]
        left << [ "#{I18n.t('billing_pdf.billing_address')} : #{issuer.fetch('billing_address')}", :normal, 9 ]
      end
      %w[siren siret vat_number legal_form registration].each do |field|
        left << [ "#{I18n.t("billing_pdf.#{field}")} : #{issuer.fetch(field)}", :normal, 9 ]
      end
      capital = issuer.fetch("capital")
      if gaec
        nature = @document.legal_snapshot.dig("declarations", "gaec", "capital_nature")
        nature_label = I18n.t("billing_pdf.capital_natures.#{nature}")
        capital = "#{BillingLegalSnapshot.gaec_capital_display!(capital)} (#{nature_label})"
      end
      left << [ "#{I18n.t('billing_pdf.capital')} : #{capital}", :normal, 9 ]
      right = [
        [ "#{I18n.t('billing_pdf.customer')} : #{@customer_name}", :bold, 9 ],
        [ customer.fetch("address"), :normal, 9 ],
        [ "#{I18n.t('billing_pdf.billing_address')} : #{customer.fetch('billing_address')}", :normal, 9 ],
        [ "#{I18n.t('billing_pdf.siren')} : #{customer.fetch('siren')}", :normal, 9 ]
      ]
      if [ 4, 5 ].include?(@document.legal_snapshot["version"]) && (vat = @document.legal_snapshot.dig("declarations", "customer_vat_number"))
        right << [ "#{I18n.t('billing_pdf.vat_number')} : #{vat}", :normal, 9 ]
      end
      width = (@pdf.bounds.width - 24) / 2
      heights = [ left, right ].map do |entries|
        entries.sum do |value, style, size|
          validate_text!(value, style:)
          line_height = nil
          @pdf.font("Document", style:) { line_height = @pdf.height_of(value.to_s, width:, size:) }
          line_height + 1
        end
      end
      height = heights.max
      raise RowTooLarge if height > @pdf.bounds.height

      @pdf.start_new_page if @pdf.cursor < height
      top = @pdf.cursor
      [ left, right ].each_with_index do |entries, index|
        @pdf.bounding_box([ index * (width + 24), top ], width:) do
          entries.each do |value, style, size|
            text(value, style:, size:, align: index.zero? ? :left : :right)
            @pdf.move_down(1)
          end
        end
      end
      @pdf.move_cursor_to(top - height)
    end

    def rows_by_note
      fiscal = @document.fiscal_snapshot
      lines = fiscal.fetch("lines")
      fees = fiscal.fetch("fees")
      raise MissingData, [ :fiscal_lines ] unless lines.is_a?(Array) && fees.is_a?(Array) && (lines.any? || fees.any?)

      sources = if @document.kind == "credit"
        ids = lines.map { |line| line.fetch("original_line_id") }
        @invoice.billing_invoice_lines.where(id: ids).pluck(:id, :delivery_note_id).to_h
      else
        {}
      end
      rows = lines.map do |line|
        note_id = @document.kind == "credit" ? sources.fetch(line.fetch("original_line_id")) : line.fetch("source_note_id")
        item = line.fetch("item")
        fiscal_price = item.fetch("price_rule").fetch("fiscal")
        unit_discount = fiscal_price["discount_unit_ht_cents"]
        percentage_discount = fiscal_price["discount_percent"]
        discount = if !unit_discount.nil? && unit_discount != 0
          "#{money(fiscal_price.fetch('discount_unit_ht_cents'))} / #{UnitOfMeasure.label(item.fetch('unit_code'))}"
        elsif !percentage_discount.nil? && !BigDecimal(percentage_discount.to_s).zero?
          "#{decimal(fiscal_price.fetch('discount_percent'))} %"
        else
          NO_DISCOUNT
        end
        [ note_id, [
          item.fetch("product_name"),
          money(fiscal_price.fetch("gross_unit_ht_cents")),
          "#{decimal(ExactQuantity.format(line.fetch('quantity')))}\u00a0#{UnitOfMeasure.label(item.fetch('unit_code'))}",
          discount, money(line.fetch("base_cents")), "#{decimal(line.fetch('tax_rate_percent'))} %",
          "#{money(line.fetch('commercial_cents'))} #{item.fetch('price_basis').upcase}"
        ] ]
      end
      rows.concat(fees.map do |fee|
        description = if [ 3, 4, 5 ].include?(@document.legal_snapshot&.fetch("version"))
          delivery = @document.legal_snapshot.fetch("operation").fetch("deliveries")
            .find { |entry| entry.fetch("note_id") == fee.fetch("source_note_id") }
          raise MissingData, [ :fee_description ] unless delivery&.dig("fee", "description").present?
          raise MissingData, [ :fee_kind ] unless delivery.dig("fee", "kind") == "accessory"

          declared = delivery.fetch("fee").fetch("description")
          if declared.downcase.include?("frais accessoires")
            declared
          else
            I18n.t("billing_pdf.accessory_fee", description: declared)
          end
        else
          I18n.t("billing_pdf.fee")
        end
        [ fee.fetch("source_note_id"), [
          description, money(fee.fetch("base_cents")), "1", NO_DISCOUNT, money(fee.fetch("base_cents")),
          "#{decimal(fee.fetch('tax_rate_percent'))} %", "#{money(fee.fetch('commercial_cents'))} #{fee.fetch('item').fetch('price_basis').upcase}"
        ] ]
      end)
      rows.group_by(&:first).sort.to_h.transform_values { |group| group.map(&:last) }
    end

    def table_header
      render_row(%w[description unit_price quantity discount net tax amount].map { |key| I18n.t("billing_pdf.columns.#{key}") }, header: true)
    end

    def table_widths(rows)
      fractions = [ 0.30, 0.13, 0.10, 0.12, 0.12, 0.09, 0.14 ]
      available = @pdf.bounds.width
      minimum = [ 80.0 ]
      @pdf.font("Document", style: :normal) do
        (1...fractions.size).each do |index|
          minimum << rows.map { |row| @pdf.width_of(row.fetch(index).to_s, size: 8) }.max + 6
        end
      end
      raise RowTooLarge if minimum.sum > available

      widths = fractions.each_with_index.map { |fraction, index| [ available * fraction, minimum.fetch(index) ].max }
      excess = widths.sum - available
      if excess.positive?
        surplus = widths.zip(minimum).sum { |width, min| width - min }
        widths = widths.zip(minimum).map { |width, min| width - excess * (width - min) / surplus }
      end
      widths
    end

    def render_row(cells, header: false)
      widths = @table_widths
      size = header ? 7 : 8
      cells.each { |value| validate_text!(value, style: header ? :bold : :normal) }
      height = nil
      @pdf.font("Document", style: header ? :bold : :normal) do
        height = cells.zip(widths).map { |value, width| @pdf.height_of(value.to_s, width: width - 4, size: size) }.max + 4
      end
      raise RowTooLarge if height > @pdf.bounds.height

      if @pdf.cursor < height
        @pdf.start_new_page
        unless header
          text(I18n.t("billing_pdf.delivery_note", id: @current_note_id), style: :bold)
          table_header
        end
        raise RowTooLarge if @pdf.cursor < height
      end
      top = @pdf.cursor
      left = 0
      cells.zip(widths).each_with_index do |(value, width), index|
        overflow = @pdf.text_box(value.to_s, at: [ left + 2, top - 2 ], width: width - 4, height: height - 2,
          size: size, align: index.zero? ? :left : :right, style: header ? :bold : :normal,
          single_line: !header && index.positive?)
        raise RowTooLarge if overflow.present?

        left += width
      end
      @pdf.move_down(height)
      @pdf.stroke_color("D0D0D0")
      @pdf.stroke_horizontal_rule
      @pdf.stroke_color("000000")
    end

    def render_summary
      entries = total_entries
      entries.concat(legal_term_entries) if @document.legal_snapshot
      height = entries.sum do |value, options|
        if value.nil?
          options.fetch(:space)
        else
          style = options.fetch(:style, :normal)
          validate_text!(value, style:)
          measured = nil
          @pdf.font("Document", style:) { measured = @pdf.height_of(value.to_s, width: @pdf.bounds.width) }
          measured
        end
      end
      @pdf.start_new_page if height <= @pdf.bounds.height && height > @pdf.cursor
      entries.each do |value, options|
        value.nil? ? @pdf.move_down(options.fetch(:space)) : text(value, **options)
      end
    end

    def total_entries
      totals = @document.fiscal_snapshot.fetch("totals")
      entries = []
      totals.fetch("rates").each do |rate|
        entries << [ I18n.t("billing_pdf.rate_total", rate: decimal(rate.fetch("tax_rate_percent")),
          base: money(rate.fetch("base_cents")), tax: money(rate.fetch("tax_cents"))), { align: :right } ]
      end

      totals.fetch("qualifications").each do |qualification|
        if qualification["tax_treatment"] == "exempt" && qualification["tax_legal_reference"].blank?
          raise MissingData, [ :exemption_mention ]
        end
        next unless qualification["tax_legal_reference"].present?

        if [ 3, 4, 5 ].include?(@document.legal_snapshot&.fetch("version")) && qualification["tax_treatment"] == "exempt"
          declaration = @document.legal_snapshot.fetch("exemption_confirmations").find do |entry|
            entry.fetch("tax_legal_reference") == qualification.fetch("tax_legal_reference")
          end
          unless declaration && declaration["confirmed"] == true && legal_fields_present?(declaration, %w[legal_mention])
            raise MissingData, [ :exemption_mention ]
          end

          entries << [ I18n.t("billing_pdf.exemption", mention: declaration.fetch("legal_mention"),
            reference: qualification.fetch("tax_legal_reference")), {} ]
        else
          entries << [ I18n.t("billing_pdf.tax_reference", rate: decimal(qualification.fetch("tax_rate_percent")),
            reference: qualification.fetch("tax_legal_reference")), {} ]
        end
      end
      entries << [ "#{I18n.t('billing_pdf.net_total')} : #{money(totals.fetch('base_cents'))}", { align: :right } ]
      entries << [ "#{I18n.t('billing_pdf.tax_total')} : #{money(totals.fetch('tax_cents'))}", { align: :right } ]
      total_label = @document.kind == "credit" ? "credit_total" : "total"
      entries << [ "#{I18n.t("billing_pdf.#{total_label}")} : #{money(totals.fetch('total_cents'))}", { align: :right, style: :bold } ]
      if @document.kind == "credit"
        entries << [ I18n.t("billing_pdf.credit_tax_adjustment", tax: money(totals.fetch("tax_cents"))), {} ]
      end
      if @document.kind == "credit" && @document.fiscal_snapshot.key?("after_reduction")
        entries << [ nil, { space: 8 } ]
        entries << [ I18n.t("billing_pdf.after_reduction"), { style: :bold } ]
        rates = @document.fiscal_snapshot.fetch("after_reduction").fetch("rates")
        rates.each do |rate|
          entries << [ I18n.t("billing_pdf.rate_total", rate: decimal(rate.fetch("tax_rate_percent")),
            base: money(rate.fetch("base_cents")), tax: money(rate.fetch("tax_cents"))), { align: :right } ]
        end
        remaining_base = rates.sum { |rate| rate.fetch("base_cents") }
        remaining_tax = rates.sum { |rate| rate.fetch("tax_cents") }
        entries << [ "#{I18n.t('billing_pdf.net_total')} : #{money(remaining_base)}", { align: :right } ]
        entries << [ "#{I18n.t('billing_pdf.tax_total')} : #{money(remaining_tax)}", { align: :right } ]
        entries << [ "#{I18n.t('billing_pdf.total')} : #{money(remaining_base + remaining_tax)}", { align: :right, style: :bold } ]
        entries << [ I18n.t("billing_pdf.after_reduction_not_payment_balance"), {} ]
      end
      entries
    end

    def legal_term_entries
      legal = @document.legal_snapshot
      operation = legal.fetch("operation")
      entries = [ [ "#{I18n.t('billing_pdf.operation_category')} : #{I18n.t("billing_pdf.categories.#{operation.fetch('category')}")}", {} ] ]
      entries << [ I18n.t("billing_pdf.vat_on_debits"), {} ] if operation.fetch("vat_on_debits")
      if @document.kind == "credit"
        if [ 4, 5 ].include?(legal.fetch("version"))
          entries << [ I18n.t("billing_pdf.credit_intention",
            intention: I18n.t("billing_pdf.credit_intentions.#{legal.fetch('credit_intention')}")), {} ]
        end
        return entries
      end

      payment = legal.fetch("payment")
      entries << [ I18n.t("billing_pdf.due_on", date: I18n.l(Date.iso8601(payment.fetch("due_on")))), {} ]
      if legal.fetch("version") == 5 && payment.fetch("fresh_produce").fetch("payable_on_receipt")
        entries << [ I18n.t("billing_pdf.payable_on_receipt"), {} ]
        fresh = payment.fetch("fresh_produce")
        if fresh.fetch("deadlines").any? { |deadline| Date.iso8601(deadline.fetch("legal_due_on")) < Date.iso8601(fresh.fetch("issued_on")) }
          entries << [ I18n.t("billing_pdf.late_issuance"), {} ]
        end
      end
      if [ 3, 4, 5 ].include?(legal.fetch("version"))
        discount = payment.fetch("discount")
        discount_text = case discount.fetch("kind")
        when "none"
          I18n.t("billing_pdf.no_discount")
        when "percentage"
          raise MissingData, [ :discount ] unless %w[invoice_ht invoice_ttc].include?(discount["base"])

          I18n.t("billing_pdf.percentage_discount", rate: decimal(discount.fetch("rate_percent")),
            base: I18n.t("billing_pdf.discount_bases.#{discount.fetch('base')}"),
            date: I18n.l(Date.iso8601(discount.fetch("until_on"))))
        else
          raise MissingData, [ :discount ]
        end
        penalty = payment.fetch("late_penalty")
        penalty_text = case penalty.fetch("kind")
        when "fixed_annual_rate"
          I18n.t("billing_pdf.fixed_penalty", rate: decimal(penalty.fetch("rate_percent")))
        when "ecb_plus_10_points"
          I18n.t("billing_pdf.ecb_penalty")
        else
          raise MissingData, [ :late_penalty ]
        end
        entries << [ "#{I18n.t('billing_pdf.discount_conditions')} : #{discount_text}", {} ]
        entries << [ "#{I18n.t('billing_pdf.late_penalty_rate')} : #{penalty_text}", {} ]
        entries << [ "#{I18n.t('billing_pdf.recovery_indemnity_late')} : #{money(payment.fetch('recovery_indemnity_cents'))}", {} ]
      else
        entries << [ "#{I18n.t('billing_pdf.discount_conditions')} : #{payment.fetch('discount_conditions')}", {} ]
        entries << [ "#{I18n.t('billing_pdf.late_penalty_rate')} : #{payment.fetch('late_penalty_rate')}", {} ]
        entries << [ "#{I18n.t('billing_pdf.recovery_indemnity')} : #{money(payment.fetch('recovery_indemnity_cents'))}", {} ]
      end
      entries
    end

    def ensure_space!(height)
      @pdf.start_new_page if @pdf.cursor < height
    end

    def money(cents)
      raise MissingData, [ :invalid_amount ] unless cents.is_a?(Integer) && cents >= 0

      "#{cents / 100},#{format('%02d', cents % 100)} €"
    end

    def decimal(value)
      value.to_s.tr(".", ",")
    end

    def text(value, **options)
      validate_text!(value, style: options.fetch(:style, :normal))
      @pdf.text(value.to_s, **options)
    end

    def validate_text!(value, style: :normal)
      value = value.to_s
      valid = false
      @pdf.font("Document", style:) do
        valid = value.valid_encoding? &&
          value.each_char.all? { |character| character.match?(/\s/) || @pdf.font.glyph_present?(character) }
      end
      raise UnsupportedCharacter unless valid
    end
end
