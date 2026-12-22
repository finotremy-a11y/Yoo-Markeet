require "minitest/autorun"
require "action_view"
require "active_support/all"
require "bigdecimal"
require "money"
require "nokogiri"
require "securerandom"
require "prawn"
require "pdf/reader"
require "rails"
require_relative "../../app/services/exact_quantity"
require_relative "../../app/services/product_pricing"
require_relative "../../app/services/unit_of_measure"
require_relative "../../app/services/invoice_draft_source_check"
require_relative "../../app/services/invoice_draft_selection_summary"
require_relative "../../app/services/draft_document_pdf"

class InvoiceDraftSelectionUnitTest < Minitest::Test
  class View < ActionView::Base.with_empty_template_cache
    def shop_context_form_with(**options, &block)
      form_with(**options, &block)
    end

    def shop_context_button_to(*arguments, **options)
      button_to(*arguments, **options)
    end

    def new_seller_professional_customer_invoice_draft_path(*)
      "/customer/drafts/new"
    end

    def seller_professional_customer_invoice_drafts_path(*)
      "/customer/drafts"
    end

    def delivery_note_path(note)
      "/notes/#{note.id}"
    end

    def invoice_draft_version_path(*)
      "/draft/version"
    end

    def policy(*)
      Struct.new(:can_update) { def update? = can_update }.new(false)
    end
  end

  def setup
    @original_backend = I18n.backend
    I18n.backend = I18n::Backend::Simple.new
    I18n.backend.load_translations(
      File.join(Gem::Specification.find_by_name("rails-i18n").full_gem_path, "rails/locale/fr.yml"),
      File.expand_path("../../config/locales/fr.yml", __dir__),
      File.expand_path("../../config/locales/invoicing.fr.yml", __dir__),
      File.expand_path("../../config/locales/professionals.fr.yml", __dir__)
    )
  end

  def teardown
    I18n.backend = @original_backend
  end

  def test_renders_sources_reasons_and_distinct_selection_modes
    item = {
      "id" => 1, "product_name" => "<Produit synthétique>", "unit_code" => "kg", "quantity" => "1.5",
      "unit_price_cents" => 200, "line_total_cents" => 300, "price_basis" => "ht"
    }
    valid = { "items" => [ item ], "subtotal_cents" => 300, "fee_cents" => 0, "total_cents" => 300 }
    incomplete = valid.merge("items" => [ item.merge("price_basis" => nil) ], "fee_cents" => 10, "total_cents" => 310)
    note = Struct.new(:id, :snapshot, :delivered_at)
    assigns = {
      customer: Struct.new(:name).new("Client synthétique"),
      month: "2026-12",
      notes: [ note.new(1, valid, Time.utc(2026, 12, 1)), note.new(2, incomplete, Time.utc(2026, 12, 2)) ],
      selected_notes: [], selected_ids: [],
      note_reasons: { 1 => [], 2 => %i[unknown_price_basis fee_attachment_unverified] },
      pagy: Struct.new(:page, :pages, :previous, :next).new(1, 1, nil, nil)
    }
    view = View.new(ActionView::LookupContext.new([ File.expand_path("../../app/views", __dir__) ]), assigns, nil)
    template = File.read(File.expand_path("../../app/views/seller/invoice_drafts/new.html.erb", __dir__))
    html = I18n.with_locale(:fr) { view.render(inline: template) }
    document = Nokogiri::HTML.fragment(html)

    assert_equal 1, document.css("input#note_1:not([disabled])").size
    assert_equal 1, document.css("input#note_2[disabled]").size
    assert_empty document.css("script")
    assert_includes document.text, "<Produit synthétique>"
    assert_includes document.text, "Base de prix non renseignée"
    assert_includes document.text, I18n.t("invoicing.source_errors.fee_attachment_unverified", locale: :fr)
    assert_includes document.text, I18n.t("invoicing.source_totals.total_cents", locale: :fr)
    assert_includes document.text, I18n.t("professionals.draft_notice", locale: :fr)
    assert_includes document.text, I18n.t("invoicing.delivery_proof_unverified", locale: :fr)
    details = document.at_css("article details")
    assert_includes details.text, "<Produit synthétique>"
    assert_includes details.text, "1.5 kg"
    assert_includes details.text, Money.new(200, "EUR").format
    assert_includes details.text, Money.new(300, "EUR").format
    assert_equal "1", document.at_css('input[name="invoice_draft[preview_month]"]')&.[]("value")
  end

  def test_selection_preserves_other_pages_and_flags_a_newly_ineligible_note
    note = Struct.new(:id, :snapshot, :delivered_at)
    selected = note.new(1, {}, Time.utc(2026, 12, 1))
    unavailable = note.new(2, {}, Time.utc(2026, 12, 2))
    assigns = {
      customer: Struct.new(:name).new("Client synthétique"), month: "2026-12",
      notes: [ unavailable ], selected_notes: [ selected, unavailable ], selected_ids: [ 1, 2 ],
      note_reasons: { 1 => [], 2 => [ :already_selected ] },
      selection_summary: InvoiceDraftSelectionSummary.call(notes: [ selected, unavailable ],
        reasons: { 1 => [], 2 => [ :already_selected ] }),
      pagy: Struct.new(:page, :pages, :previous, :next).new(2, 2, 1, nil)
    }
    view = View.new(ActionView::LookupContext.new([ File.expand_path("../../app/views", __dir__) ]), assigns, nil)
    template = File.read(File.expand_path("../../app/views/seller/invoice_drafts/new.html.erb", __dir__))
    document = Nokogiri::HTML.fragment(I18n.with_locale(:fr) { view.render(inline: template) })

    hidden = document.css('input[type="hidden"][name="invoice_draft[delivery_note_ids][]"]').map { |input| input["value"] }
    assert_equal %w[1 2], hidden.sort
    assert_equal 1, document.css("input#note_2[checked][disabled]").size
    assert_equal 1, document.css('button[name="invoice_draft[remove_id]"][value="2"]').size
    assert_equal 1, document.css('button[name="invoice_draft[target_page]"][value="1"]').size
    assert_equal "2", document.at_css('form[action="/customer/drafts"] button[type="submit"]')&.[]("value")
    assert_equal I18n.t("invoicing.remove_selection_note", id: 2, locale: :fr),
      document.at_css('button[name="invoice_draft[remove_id]"][value="2"]')&.[]("aria-label")
    assert_includes document.text, I18n.t("invoicing.source_errors.already_selected", locale: :fr)
    assert_includes document.text, I18n.t("invoicing.month_selection_notice", locale: :fr)
  end

  def test_source_details_reports_missing_amounts_without_inventing_them
    view = View.new(ActionView::LookupContext.new([ File.expand_path("../../app/views", __dir__) ]), {}, nil)
    snapshot = {
      "items" => [ { "id" => 1, "product_name" => "<Produit>", "unit_code" => "piece", "quantity" => "1",
        "unit_price_cents" => 200, "line_total_cents" => 200, "price_basis" => nil } ],
      "subtotal_cents" => 200, "fee_cents" => nil, "total_cents" => nil
    }

    html = I18n.with_locale(:fr) { view.render(partial: "invoice_drafts/source_details", locals: { snapshot: snapshot }) }
    document = Nokogiri::HTML.fragment(html)
    assert_includes document.text, "<Produit>"
    assert_includes document.text, "1 pièce"
    assert_empty document.css("produit")
    assert_includes document.text, I18n.t("invoicing.source_price_bases.unknown", locale: :fr)
    assert_includes document.text, I18n.t("invoicing.source_errors.incomplete_totals", locale: :fr)
    refute_includes document.text, I18n.t("invoicing.source_totals.total_cents", locale: :fr)

    html = I18n.with_locale(:fr) { view.render(partial: "invoice_drafts/source_details", locals: { snapshot: nil }) }
    assert_includes Nokogiri::HTML.fragment(html).text, I18n.t("invoicing.source_errors.incomplete_source", locale: :fr)
  end

  def test_selection_preview_shows_all_selected_lines_and_only_a_verified_total
    item = { "id" => 1, "product_name" => "Produit synthétique", "unit_code" => "kg", "quantity" => "1.5",
      "unit_price_cents" => 200, "line_total_cents" => 300, "price_basis" => "ht" }
    note = Struct.new(:id, :snapshot, :delivered_at)
    selected = [ 1, 2 ].map do |id|
      note.new(id, { "items" => [ item ], "subtotal_cents" => 300, "fee_cents" => 0, "total_cents" => 300 },
        Time.utc(2026, 12, 1))
    end
    reasons = { 1 => [], 2 => [] }
    assigns = {
      customer: Struct.new(:name).new("Client"), month: "2026-12", notes: [ selected.first ],
      selected_notes: selected, selected_ids: [ 1, 2 ], note_reasons: reasons, month_preview: true,
      selection_summary: InvoiceDraftSelectionSummary.call(notes: selected, reasons: reasons),
      pagy: Struct.new(:page, :pages, :previous, :next).new(1, 2, nil, 2)
    }
    view = View.new(ActionView::LookupContext.new([ File.expand_path("../../app/views", __dir__) ]), assigns, nil)
    template = File.read(File.expand_path("../../app/views/seller/invoice_drafts/new.html.erb", __dir__))
    document = Nokogiri::HTML.fragment(I18n.with_locale(:fr) { view.render(inline: template) })
    assert_equal 2, document.css("div.rounded-xl details[open]").size
    assert_includes document.text, "1.5 kg"
    assert_includes document.text, Money.new(200, "EUR").format
    assert_includes document.text, Money.new(300, "EUR").format
    assert_includes document.text, I18n.t("invoicing.selection_total", basis: "HT", amount: Money.new(600, "EUR").format, locale: :fr)
    assert_includes document.text, I18n.t("invoicing.delivery_proof_unverified", locale: :fr)
    assert_equal 2, document.css('input[name="invoice_draft[reviewed_note_ids][]"]').size
    assert_equal 1, document.css('button[name="invoice_draft[all_available]"]:not([disabled])').size

    selected.last.snapshot["items"] = [ item.merge("price_basis" => "ttc") ]
    selected.first.snapshot["items"] = [ item.merge("price_basis" => "ht") ]
    assigns[:selection_summary] = InvoiceDraftSelectionSummary.call(notes: selected, reasons: reasons)
    view = View.new(ActionView::LookupContext.new([ File.expand_path("../../app/views", __dir__) ]), assigns, nil)
    document = Nokogiri::HTML.fragment(I18n.with_locale(:fr) { view.render(inline: template) })
    assert_includes document.text, I18n.t("invoicing.selection_total_errors.mixed_price_bases", locale: :fr)
    refute_includes document.text, I18n.t("invoicing.selection_total", basis: "HT", amount: Money.new(600, "EUR").format, locale: :fr)
    assert_equal 1, document.css('button[name="invoice_draft[all_available]"][disabled]').size

    selected.last.snapshot["items"] = [ item.merge("price_basis" => nil) ]
    assigns[:note_reasons] = { 1 => [], 2 => %i[unknown_price_basis fee_attachment_unverified] }
    assigns[:selection_summary] = InvoiceDraftSelectionSummary.call(notes: selected, reasons: assigns[:note_reasons])
    view = View.new(ActionView::LookupContext.new([ File.expand_path("../../app/views", __dir__) ]), assigns, nil)
    document = Nokogiri::HTML.fragment(I18n.with_locale(:fr) { view.render(inline: template) })
    assert_includes document.text, I18n.t("invoicing.selection_total_errors.unknown_basis", locale: :fr)
    assert_includes document.text, I18n.t("invoicing.selection_total_errors.invalid_sources", locale: :fr)
    assert_includes document.text, I18n.t("invoicing.source_errors.fee_attachment_unverified", locale: :fr)
    assert_equal 1, document.css('button[name="invoice_draft[all_available]"][disabled]').size
  end

  def test_draft_and_version_show_unverified_delivery_without_claiming_issuance
    draft = Struct.new(:id, :month, :status) { def abandoned? = false }.new(1, Date.new(2026, 12, 1), "preparing")
    pagination = Struct.new(:page, :pages).new(1, 1)
    version = Struct.new(:invoice_draft_id, :snapshot, :created_at, :invoice_draft, :redacted_at, :number)
      .new(1, { "month" => "2026-12-01" }, Time.utc(2026, 12, 2), draft, nil, 1)
    cases = {
      "invoice_drafts/show.html.erb" => {
        draft: draft, versions: [], versions_pagy: pagination, notes: [], notes_pagy: pagination,
        events: [], events_pagy: pagination, masked_sources: false
      },
      "invoice_draft_versions/show.html.erb" => {
        version: version, rows: [], pagy: pagination, masked_sources: true
      }
    }

    cases.each do |path, assigns|
      view = View.new(ActionView::LookupContext.new([ File.expand_path("../../app/views", __dir__) ]), assigns, nil)
      template = File.read(File.expand_path("../../app/views/#{path}", __dir__))
      html = I18n.with_locale(:fr) { view.render(inline: template) }
      text = Nokogiri::HTML.fragment(html).text
      assert_includes text, I18n.t("professionals.draft_notice", locale: :fr)
      assert_includes text, I18n.t("invoicing.delivery_proof_unverified", locale: :fr)
    end
  end

  def test_draft_pdfs_show_unverified_delivery_without_claiming_issuance
    content = {
      "professional" => { "name" => "Client synthétique" },
      "items" => [ { "product_name" => "Produit synthétique", "quantity" => "1", "unit_code" => "piece",
        "unit_price_cents" => 200, "line_total_cents" => 200 } ],
      "subtotal_cents" => 200, "fee_cents" => 0, "total_cents" => 200
    }
    delivery = { "note_id" => 1, "delivered_at" => Time.utc(2026, 12, 1).iso8601(6), "content" => content }
    snapshot = content.slice("subtotal_cents", "fee_cents", "total_cents").merge("month" => "2026-12-01")
    version = Struct.new(:invoice_draft_id, :number, :snapshot, :created_at).new(1, 1, snapshot, Time.utc(2026, 12, 2))
    note = Struct.new(:id, :delivered_at, :created_at, :snapshot).new(1, Time.utc(2026, 12, 1), Time.utc(2026, 12, 1), content)

    original_root = Rails.method(:root)
    root = Pathname.new(File.expand_path("../..", __dir__))
    Rails.define_singleton_method(:root) { root }
    pdfs = I18n.with_locale(:fr) do
      [ DraftDocumentPdf.invoice(version, deliveries: [ delivery ], masked: false),
        DraftDocumentPdf.invoice(version, deliveries: [], masked: true), DraftDocumentPdf.delivery(note) ]
    end
    pdfs.each do |pdf|
      text = PDF::Reader.new(StringIO.new(pdf)).pages.map(&:text).join(" ").gsub(/\s+/, " ")
      assert_includes text, "BROUILLON — NON ÉMIS"
      assert_includes text, "Preuve matérielle de livraison : non vérifiée dans ce parcours."
      assert_includes text, "L’émission réelle reste fermée."
    end
  ensure
    Rails.define_singleton_method(:root, original_root) if original_root
  end
end
