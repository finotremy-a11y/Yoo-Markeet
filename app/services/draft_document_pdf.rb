class DraftDocumentPdf
  class UnsupportedCharacter < StandardError; end

  def self.invoice(version, deliveries:, masked:)
    new(
      title: I18n.t("invoicing.title"),
      reference: I18n.t("invoicing.version_reference", id: version.invoice_draft_id, version: version.number),
      deliveries: deliveries, totals: version.snapshot, created_at: version.created_at, masked: masked
    ).render
  end

  def self.delivery(note)
    new(
      title: I18n.t("professionals.delivery_note"),
      reference: I18n.t("invoicing.note_reference", id: note.id),
      deliveries: [ { "note_id" => note.id, "delivered_at" => note.delivered_at.iso8601(6), "content" => note.snapshot } ],
      totals: note.snapshot, created_at: note.created_at
    ).render
  end

  def initialize(title:, reference:, deliveries:, totals:, created_at:, masked: false)
    @title, @reference, @deliveries, @totals = title, reference, deliveries, totals
    @masked = masked
    @pdf = Prawn::Document.new(page_size: "A4", margin: [ 88, 40, 60, 40 ],
      info: { Title: "#{I18n.t("professionals.draft_notice")} - #{title}", CreationDate: created_at })
    @pdf.font_families.update("Document" => {
      normal: Rails.root.join("vendor/fonts/DejaVuSans.ttf").to_s,
      bold: Rails.root.join("vendor/fonts/DejaVuSans-Bold.ttf").to_s
    })
    @pdf.font("Document", size: 10)
  end

  def render
    @pdf.repeat(:all) do
      @pdf.bounding_box([ 0, @pdf.bounds.top + 52 ], width: @pdf.bounds.width, height: 45) do
        text(I18n.t("professionals.draft_notice"), style: :bold, size: 14)
        text(@reference, size: 10)
      end
    end
    text(@title, style: :bold, size: 16)
    text(I18n.t("invoicing.period", month: @totals.fetch("month")[0, 7])) if @totals["month"]
    text(I18n.t("invoicing.pdf_notice"))
    text(I18n.t("invoicing.delivery_proof_unverified"))
    text(I18n.t("invoicing.masked_sources")) if @masked
    @deliveries.each { |delivery| render_delivery(delivery) }
    @pdf.move_down(12)
    unless @masked
      %w[subtotal fee total].each do |field|
        text("#{I18n.t("orders.#{field}")} : #{money(@totals.fetch("#{field}_cents"))}", style: :bold)
      end
    end
    @pdf.number_pages(I18n.t("invoicing.pdf_page"), at: [ 0, -25 ], width: @pdf.bounds.width, align: :right)
    @pdf.render
  end

  private
    def render_delivery(delivery)
      content = delivery.fetch("content")
      @pdf.move_down(12)
      text(I18n.t("invoicing.note_reference", id: delivery.fetch("note_id")), style: :bold)
      text(I18n.l(Time.iso8601(delivery.fetch("delivered_at")).in_time_zone("Paris"), format: :short))
      if (professional = content["professional"])
        text(professional.fetch("name"))
        %w[reference commercial_terms payment_terms instructions].each do |field|
          text("#{I18n.t("professionals.#{field}")} : #{professional[field]}") if professional[field].present?
        end
        professional.fetch("recipients", {}).each do |function, recipient|
          text("#{I18n.t("professionals.functions.#{function}")} : #{recipient.fetch("name")} · #{recipient.fetch("email_address")} · #{recipient["phone"]}")
        end
      else
        text(I18n.t("invoicing.redacted_source"))
      end
      if (fulfillment = content["fulfillment"])
        point = fulfillment.fetch("point")
        text("#{I18n.t("fulfillment.modes.#{point.fetch("mode")}")} · #{point.fetch("name")}")
        text(point.fetch("location"))
        text(point["instructions"]) if point["instructions"].present?
        text(I18n.t("orders.confirmed_at", time: I18n.l(Time.iso8601(content.fetch("fulfillment_at")).in_time_zone("Paris"), format: :short)))
      end
      content.fetch("items").each do |item|
        @pdf.move_down(6)
        text(item.fetch("product_name"))
        text(I18n.t("invoicing.pdf_line", quantity: ExactQuantity.format(item.fetch("quantity")),
          unit: UnitOfMeasure.label(item.fetch("unit_code")), price: money(item.fetch("unit_price_cents")),
          total: money(item.fetch("line_total_cents"))))
      end
      text("#{I18n.t("orders.fee")} : #{money(content.fetch("fee_cents"))}")
      text("#{I18n.t("orders.total")} : #{money(content.fetch("total_cents"))}", style: :bold)
    end

    def money(cents)
      Money.new(cents, "EUR").format
    end

    def text(value, **options)
      value = value.to_s
      unless value.each_char.all? { |character| character.match?(/\s/) || @pdf.font.glyph_present?(character) }
        raise UnsupportedCharacter
      end

      @pdf.text(value, **options)
    end
end
