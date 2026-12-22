require "prawn"
require Rails.root.join("lib/billing_isolated_schema_guard")

class BillingB2cInvoicePdf
  FLAG = BillingB2cInvoiceWorkflow::FLAG
  TRANSLATION_SCOPE = "invoicing.b2c_test_invoice"
  TRANSLATIONS = %w[marker notice title home_delivery pickup item fee tax total].map do |key|
    "#{TRANSLATION_SCOPE}.#{key}"
  end.freeze
  TRANSLATION_SAMPLES = {
    "title" => { number: "1" },
    "item" => { name: "Article", quantity: "1", amount: "1,00 €" },
    "fee" => { amount: "1,00 €" },
    "tax" => { rate: "20", base: "1,00 €", tax: "0,20 €" },
    "total" => { amount: "1,20 €" }
  }.freeze
  MARKER_REQUIREMENTS = [ "TEST", "NON VALABLE" ].freeze
  FONT_FAMILY = "Document"

  def self.render(document:, shop_name:, fulfillment:, fiscal:)
    require_test_access!
    raise BillingDocumentFileArchive::InvalidFile unless document.is_a?(BillingDocument) &&
      document.kind == "invoice" && document.number.is_a?(Integer) && document.number.positive? &&
      fulfillment.is_a?(Hash) && %w[delivery pickup].include?(fulfillment["mode"]) && fiscal.is_a?(Hash) &&
      fiscal["lines"].is_a?(Array) && fiscal["fees"].is_a?(Array) && fiscal["totals"].is_a?(Hash)

    pdf = Prawn::Document.new(page_size: "A4", margin: [ 82, 42, 48, 42 ])
    configure_font!(pdf)
    pdf.font(FONT_FAMILY, size: 10)
    pdf.repeat(:all, dynamic: true) do
      pdf.bounding_box([ 0, pdf.bounds.top + 55 ], width: pdf.bounds.width, height: 38) do
        pdf.text translated_with_font!("marker", pdf:)
        pdf.text translated_with_font!("notice", pdf:)
      end
    end

    pdf.text translated_with_font!("title", pdf:, number: document.number), style: :bold, size: 16
    pdf.text validate_text!(shop_name, pdf:)
    fulfillment_label = fulfillment.fetch("mode") == "delivery" ? "home_delivery" : "pickup"
    pdf.text translated_with_font!(fulfillment_label, pdf:)
    pdf.move_down 12
    fiscal.fetch("lines").each do |line|
      item = line.fetch("item")
      pdf.text translated_with_font!("item", pdf:, name: validate_text!(item.fetch("product_name"), pdf:),
        quantity: validate_text!(line.fetch("quantity"), pdf:),
        amount: money_text(line.fetch("commercial_cents")))
    end
    fiscal.fetch("fees").each do |fee|
      pdf.text translated_with_font!("fee", pdf:, amount: money_text(fee.fetch("commercial_cents")))
    end
    pdf.move_down 12
    fiscal.fetch("totals").fetch("rates").each do |rate|
      pdf.text translated_with_font!("tax", pdf:, rate: validate_text!(rate.fetch("tax_rate_percent"), pdf:),
        base: money_text(rate.fetch("base_cents")), tax: money_text(rate.fetch("tax_cents")))
    end
    pdf.move_down 8
    pdf.text translated_with_font!("total", pdf:,
      amount: money_text(fiscal.dig("totals", "total_cents")), style: :bold)
    pdf.render
  rescue BillingDocumentFileArchive::InvalidFile
    raise
  rescue KeyError, TypeError, ArgumentError, I18n::MissingTranslationData => error
    raise BillingDocumentFileArchive::InvalidFile, cause: error
  end

  def self.verify!(bytes)
    require_test_access!
    require "pdf/reader"
    raise BillingDocumentFileArchive::InvalidFile unless bytes.is_a?(String) && bytes.encoding == Encoding::BINARY

    marker = marker!
    pages = PDF::Reader.new(StringIO.new(bytes)).pages
    if pages.empty? || pages.any? { |page| !page.text.include?(marker) }
      raise BillingDocumentFileArchive::InvalidFile
    end
    bytes
  rescue PDF::Reader::MalformedPDFError, PDF::Reader::UnsupportedFeatureError,
      I18n::MissingTranslationData
    raise BillingDocumentFileArchive::InvalidFile
  end

  def self.marker
    require_test_access!
    marker!
  end

  def self.translations_available?
    return false unless TRANSLATIONS.all? { |key| I18n.exists?(key, :fr) }

    pdf = Prawn::Document.new
    configure_font!(pdf)
    TRANSLATIONS.all? do |key|
      value = key.delete_prefix("#{TRANSLATION_SCOPE}.")
      translated_with_font!(value, pdf:, **TRANSLATION_SAMPLES.fetch(value, {}))
    end && marker_text_valid?(I18n.t("#{TRANSLATION_SCOPE}.marker", locale: :fr, raise: true))
  rescue BillingDocumentFileArchive::InvalidFile, I18n::MissingTranslationData, I18n::MissingInterpolationArgument
    false
  end

  def self.configure_font!(pdf)
    pdf.font_families.update(FONT_FAMILY => {
      normal: Rails.root.join("vendor/fonts/DejaVuSans.ttf").to_s,
      bold: Rails.root.join("vendor/fonts/DejaVuSans-Bold.ttf").to_s
    })
    pdf.font(FONT_FAMILY)
  end
  private_class_method :configure_font!

  def self.translated_with_font!(key, pdf:, **interpolations)
    value = I18n.t("#{TRANSLATION_SCOPE}.#{key}", locale: :fr, raise: true, **interpolations)
    validate_text!(value, pdf:)
  rescue I18n::MissingTranslationData => error
    raise BillingDocumentFileArchive::InvalidFile, cause: error
  end
  private_class_method :translated_with_font!

  def self.validate_text!(value, pdf:)
    valid = value.is_a?(String) &&
      [ Encoding::UTF_8, Encoding::US_ASCII ].include?(value.encoding) && value.valid_encoding? &&
      !value.match?(/[\p{Cc}\p{Cf}\p{Cs}\p{Co}\p{Cn}]/) &&
      value.each_char.all? { |character| pdf.font.glyph_present?(character) }
    raise BillingDocumentFileArchive::InvalidFile unless valid

    value
  rescue BillingDocumentFileArchive::InvalidFile
    raise
  rescue StandardError => error
    raise BillingDocumentFileArchive::InvalidFile, cause: error
  end
  private_class_method :validate_text!

  def self.marker!
    pdf = Prawn::Document.new
    configure_font!(pdf)
    marker = translated_with_font!("marker", pdf:)
    raise BillingDocumentFileArchive::InvalidFile unless marker_text_valid?(marker)

    marker
  end
  private_class_method :marker!

  def self.marker_text_valid?(marker)
    marker.is_a?(String) && MARKER_REQUIREMENTS.all? { |part| marker.include?(part) }
  end
  private_class_method :marker_text_valid?

  def self.money_text(cents)
    raise BillingDocumentFileArchive::InvalidFile unless cents.is_a?(Integer) && cents >= 0

    I18n.with_locale(:fr) { Money.new(cents, "EUR").format }
  end
  private_class_method :money_text

  def self.require_test_access!
    enabled = Rails.env.test? && ENV["BILLING_ISOLATED_TEST"] == "1" &&
      ENV[FLAG] == "1" && BillingFeature.enabled?
    raise BillingB2cInvoiceWorkflow::Unavailable unless enabled

    BillingIsolatedSchemaGuard.verify!
  rescue BillingIsolatedSchemaGuard::Unavailable => error
    raise BillingB2cInvoiceWorkflow::Unavailable, error.message
  end
  private_class_method :require_test_access!
end
