require "test_helper"
require "pdf/reader"

class PrivateExportPdfTest < ActiveSupport::TestCase
  test "an empty export retains its column labels" do
    pdf = PrivateExportPdf.render(title: "Essai", columns: [ "Nom", "Référence" ], rows: [])
    text = PDF::Reader.new(StringIO.new(pdf)).pages.first.text
    assert_includes text, "Nom"
    assert_includes text, "Référence"
  end

  test "long text is fully rendered across pages and unsupported characters are rejected" do
    value = "Début" + ("é" * 10_000) + "Fin"
    pdf = PrivateExportPdf.render(title: "Essai", columns: [ "Nom" ], rows: [ [ value ] ])
    reader = PDF::Reader.new(StringIO.new(pdf))
    assert_operator reader.page_count, :>, 1
    extracted = reader.pages.map(&:text).join.gsub(/\s+/, "")
    assert_includes extracted, value
    assert_raises(PrivateExportPdf::UnsupportedCharacter) do
      PrivateExportPdf.render(title: "Essai", columns: [ "Nom" ], rows: [ [ "🚜" ] ])
    end
    assert_raises(PrivateExportPdf::UnsupportedCharacter) do
      PrivateExportPdf.render(title: "Essai", columns: [ "Nom" ], rows: [ [ "avant\raprès" ] ])
    end
  end
end
