require "test_helper"
require "pdf/reader"

class DraftDocumentPdfTest < ActiveSupport::TestCase
  setup { ActsAsTenant.test_tenant = Shop.new(id: 1) }
  teardown { ActsAsTenant.test_tenant = nil }

  test "complete multipage PDFs keep French recipients exact prices and draft notice on every page of every version" do
    content = {
      "professional" => { "name" => "École des prés", "payment_terms" => "À réception",
        "recipients" => { "delivery" => { "name" => "Zoé — réception", "email_address" => "zoe@example.com", "phone" => "0102030405" } } },
      "items" => 85.times.map do |index|
        { "product_name" => "Article livré #{index + 1} — œufs", "quantity" => "1.5", "unit_code" => "kg",
          "unit_price_cents" => 151, "line_total_cents" => 227 }
      end,
      "subtotal_cents" => 19_295, "fee_cents" => 50, "total_cents" => 19_345
    }
    deliveries = [ { "note_id" => 42, "delivered_at" => Time.current.iso8601(6), "content" => content } ]
    snapshot = content.slice("subtotal_cents", "fee_cents", "total_cents").merge("month" => "2026-11-01", "deliveries" => deliveries)
    [ 1, 2 ].each do |number|
      version = InvoiceDraftVersion.new(invoice_draft_id: 7, number: number, snapshot: snapshot, created_at: Time.current)
      reader = PDF::Reader.new(StringIO.new(DraftDocumentPdf.invoice(version, deliveries: version.snapshot.fetch("deliveries"), masked: false)))
      assert_operator reader.page_count, :>, 1
      reader.pages.each do |page|
        assert_includes page.text, "BROUILLON — NON ÉMIS"
        assert_includes page.text, "Préparation interne 7 · version #{number}"
      end
      text = reader.pages.map(&:text).join("\n")
      assert_includes text, "Article livré 85 — œufs"
      assert_includes text, "Zoé — réception"
      assert_includes text, "193,45"
      assert_includes text, "1,51"
      assert_includes text, "2,27"
      assert_equal 2, text.scan("#{I18n.t("orders.fee")} :").size
    end
    note = DeliveryNote.new(id: 42, delivered_at: Time.current, created_at: Time.current, snapshot: content)
    reader = PDF::Reader.new(StringIO.new(DraftDocumentPdf.delivery(note)))
    assert_operator reader.page_count, :>, 1
    assert_includes reader.pages.last.text, "Article livré 85 — œufs"
    reader.pages.each { |page| assert_includes page.text, "BROUILLON — NON ÉMIS" }
  end

  test "unsupported glyphs are rejected rather than silently removed from a PDF" do
    content = { "professional" => { "name" => "学校" }, "items" => [], "fee_cents" => 0, "total_cents" => 0 }
    note = DeliveryNote.new(id: 1, delivered_at: Time.current, created_at: Time.current, snapshot: content)
    assert_raises(DraftDocumentPdf::UnsupportedCharacter) { DraftDocumentPdf.delivery(note) }
  end
end
