require "prawn"
require "pdf/reader"

class BillingB2cCreditPdf
  SCOPE = "invoicing.b2c_test_credit"
  FONT = "B2cCredit"
  KEYS = %w[marker notice title invoice goods_returned goods_not_delivered
    goods_returned_partial goods_not_delivered_partial item fee tax total].freeze
  SAMPLES = {
    "title" => { number: 1 }, "invoice" => { number: 1 },
    "item" => { name: "Article", quantity: "1", amount: "1,00 €" },
    "fee" => { amount: "1,00 €" }, "tax" => { rate: "20", base: "1,00 €", tax: "0,20 €" },
    "total" => { amount: "1,20 €" }
  }.freeze

  def self.translations_available?
    return false unless KEYS.all? { |key| I18n.exists?("#{SCOPE}.#{key}", :fr) }

    pdf = Prawn::Document.new
    font!(pdf)
    marker!(pdf)
    KEYS.all? { |key| text!(key, pdf:, **SAMPLES.fetch(key, {})) }
  rescue BillingDocumentFileArchive::InvalidFile, I18n::MissingTranslationData, I18n::MissingInterpolationArgument
    false
  end

  def self.render(document:, invoice:, fiscal:, reason:, partial: false)
    BillingB2cCreditWorkflow.require_test_access!
    unless document.is_a?(BillingDocument) && document.kind == "credit" &&
        document.number.is_a?(Integer) && document.number.positive? &&
        invoice.is_a?(BillingDocument) && invoice.kind == "invoice" &&
        invoice.number.is_a?(Integer) && invoice.number.positive? &&
        BillingB2cCreditWorkflow::REASONS.include?(reason) && fiscal.is_a?(Hash)
      raise BillingDocumentFileArchive::InvalidFile
    end
    pdf = Prawn::Document.new(page_size: "A4", margin: [ 82, 42, 48, 42 ])
    font!(pdf)
    pdf.font(FONT, size: 10)
    marker = marker!(pdf)
    pdf.repeat(:all, dynamic: true) do
      pdf.bounding_box([ 0, pdf.bounds.top + 55 ], width: pdf.bounds.width, height: 38) do
        pdf.text marker, style: :bold
        pdf.text text!("notice", pdf:)
      end
    end
    pdf.text text!("title", pdf:, number: document.number), style: :bold, size: 16
    pdf.text text!("invoice", pdf:, number: invoice.number)
    pdf.text text!(partial ? "#{reason}_partial" : reason, pdf:)
    pdf.move_down 12
    fiscal.fetch("lines").each do |line|
      pdf.text text!("item", pdf:, name: safe_text!(line.fetch("item").fetch("product_name"), pdf:),
        quantity: safe_text!(line.fetch("quantity"), pdf:), amount: money!(line.fetch("commercial_cents")))
    end
    fiscal.fetch("fees").each do |fee|
      pdf.text text!("fee", pdf:, amount: money!(fee.fetch("commercial_cents")))
    end
    fiscal.fetch("totals").fetch("rates").each do |rate|
      pdf.text text!("tax", pdf:, rate: safe_text!(rate.fetch("tax_rate_percent"), pdf:),
        base: money!(rate.fetch("base_cents")), tax: money!(rate.fetch("tax_cents")))
    end
    pdf.text text!("total", pdf:, amount: money!(fiscal.fetch("totals").fetch("total_cents"))), style: :bold
    pdf.render.b
  rescue BillingDocumentFileArchive::InvalidFile
    raise
  rescue KeyError, TypeError, ArgumentError, I18n::MissingTranslationData, I18n::MissingInterpolationArgument => error
    raise BillingDocumentFileArchive::InvalidFile, cause: error
  end

  def self.verify!(bytes)
    BillingB2cCreditWorkflow.require_test_access!
    unless bytes.is_a?(String) && bytes.encoding == Encoding::BINARY &&
        bytes.bytesize.between?(1, BillingDocumentFileArchive::MAX_BYTES)
      raise BillingDocumentFileArchive::InvalidFile
    end
    pdf = Prawn::Document.new
    font!(pdf)
    marker = marker!(pdf)
    pages = PDF::Reader.new(StringIO.new(bytes)).pages
    raise BillingDocumentFileArchive::InvalidFile if pages.empty? || pages.any? { |page| !page.text.include?(marker) }
    bytes
  rescue PDF::Reader::MalformedPDFError, PDF::Reader::UnsupportedFeatureError => error
    raise BillingDocumentFileArchive::InvalidFile, cause: error
  end

  def self.font!(pdf)
    pdf.font_families.update(FONT => {
      normal: Rails.root.join("vendor/fonts/DejaVuSans.ttf").to_s,
      bold: Rails.root.join("vendor/fonts/DejaVuSans-Bold.ttf").to_s
    })
    pdf.font(FONT)
  end
  private_class_method :font!

  def self.text!(key, pdf:, **args)
    raise BillingDocumentFileArchive::InvalidFile unless KEYS.include?(key) && I18n.exists?("#{SCOPE}.#{key}", :fr)
    safe_text!(I18n.t("#{SCOPE}.#{key}", locale: :fr, raise: true, **args), pdf:)
  end
  private_class_method :text!

  def self.safe_text!(text, pdf:)
    unless text.is_a?(String) && [ Encoding::UTF_8, Encoding::US_ASCII ].include?(text.encoding) &&
        text.valid_encoding? &&
        text.present? && !text.match?(/[\p{Cc}\p{Cf}\p{Cs}\p{Co}\p{Cn}]/) &&
        text.each_char.all? { |character| pdf.font.glyph_present?(character) }
      raise BillingDocumentFileArchive::InvalidFile
    end
    text
  end
  private_class_method :safe_text!

  def self.marker!(pdf)
    marker = text!("marker", pdf:)
    unless [ "AVOIR", "TEST", "NON VALABLE" ].all? { |part| marker.include?(part) }
      raise BillingDocumentFileArchive::InvalidFile
    end
    marker
  end
  private_class_method :marker!

  def self.money!(cents)
    raise BillingDocumentFileArchive::InvalidFile unless cents.is_a?(Integer) && cents >= 0
    I18n.with_locale(:fr) { Money.new(cents, "EUR").format }
  end
  private_class_method :money!
end
