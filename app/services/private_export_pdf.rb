class PrivateExportPdf
  class UnsupportedCharacter < StandardError; end

  def self.render(title:, columns:, rows:)
    pdf = Prawn::Document.new(page_size: "A4", margin: 40)
    pdf.font_families.update("Export" => {
      normal: Rails.root.join("vendor/fonts/DejaVuSans.ttf").to_s,
      bold: Rails.root.join("vendor/fonts/DejaVuSans-Bold.ttf").to_s
    })
    pdf.font("Export", size: 10)
    write = lambda do |value, **options|
      value = value.to_s
      unless value.valid_encoding? && value.each_char.all? { |character| character == "\n" || pdf.font.glyph_present?(character) }
        raise UnsupportedCharacter
      end

      pdf.text(value, **options)
    end
    write.call(title, style: :bold, size: 16)
    pdf.move_down(12)
    write.call(columns.join(" · ")) if rows.empty?
    rows.each do |row|
      columns.zip(row).each do |label, value|
        write.call("#{label} : #{value}")
      end
      pdf.move_down(10)
    end
    pdf.render
  end
end
