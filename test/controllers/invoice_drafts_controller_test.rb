require "test_helper"
require "pdf/reader"
require_relative "../test_helpers/professional_scenario_helper"

class InvoiceDraftsControllerTest < ActionDispatch::IntegrationTest
  include ProfessionalScenarioHelper

  setup do
    build_professional_scenario
    ActsAsTenant.with_tenant(@shop) do
      @order = submit_professional_order
      deliver_professional_order(@order)
      @note = @order.reload.delivery_note
    end
    @month = @note.delivered_at.in_time_zone("Paris").strftime("%Y-%m")
    Current.reset
  end

  teardown { Current.reset }

  test "seller prepares generates versions and downloads complete draft PDFs with no fiscal issuance" do
    sign_in_as(@seller)
    get new_seller_professional_customer_invoice_draft_path(@customer), params: { month: @month }
    assert_response :success
    assert_select "input[type=checkbox][value=?]", @note.id.to_s
    post seller_professional_customer_invoice_drafts_path(@customer),
      params: { invoice_draft: { month: @month, delivery_note_ids: [ @note.id ], preparation_key: "prepare" } }
    draft = ActsAsTenant.with_tenant(@shop) { InvoiceDraft.sole }
    assert_redirected_to invoice_draft_path(draft)
    follow_redirect!
    assert_includes response.body, I18n.t("invoicing.states.preparing")
    [ "one", "two" ].each_with_index do |key, index|
      post seller_invoice_draft_versions_path(draft), params: { generation_key: key }
      version = ActsAsTenant.with_tenant(@shop) { draft.invoice_draft_versions.find_by!(number: index + 1) }
      assert_redirected_to invoice_draft_version_path(draft, version)
      follow_redirect!
      assert_includes response.body, "BROUILLON — NON ÉMIS"
      assert_includes response.body, "Destinataire initial"
      assert_equal "no-store", response.headers["Cache-Control"]
      get invoice_draft_version_path(draft, version, format: :pdf)
      assert_response :success
      assert_equal "application/pdf", response.media_type
      assert_includes response.headers["Content-Disposition"], "brouillon-#{draft.id}-v#{index + 1}.pdf"
      assert_equal "no-store", response.headers["Cache-Control"]
      text = PDF::Reader.new(StringIO.new(response.body)).pages.map(&:text).join
      assert_includes text, "BROUILLON — NON ÉMIS"
      assert_includes text, "Destinataire initial"
    end
    get delivery_note_path(@note, format: :pdf)
    assert_response :success
    assert_equal "application/pdf", response.media_type
    assert_includes PDF::Reader.new(StringIO.new(response.body)).pages.first.text, "BROUILLON — NON ÉMIS"
    post seller_invoice_draft_abandonment_path(draft)
    assert_redirected_to invoice_draft_path(draft)
    follow_redirect!
    assert_includes response.body, I18n.t("invoicing.abandoned_notice")
    assert_select "form[action=?]", seller_invoice_draft_versions_path(draft), count: 0
    assert_equal 2, ActsAsTenant.with_tenant(@shop) { draft.invoice_draft_versions.count }
  end

  test "only the independent invoice permission opens one's own drafts not delivery or order permissions" do
    draft, version = create_draft
    sign_in_as(@buyer)
    get invoice_drafts_path
    assert_response :success
    assert_select "a[href=?]", invoice_draft_path(draft), count: 0
    get invoice_draft_path(draft)
    assert_response :not_found
    get invoice_draft_version_path(draft, version, format: :pdf)
    assert_response :not_found
    ActsAsTenant.with_tenant(@shop) { @access.update!(can_order: false, can_view_deliveries: false, can_view_invoice_drafts: true) }
    get invoice_drafts_path
    assert_select "a[href=?]", invoice_draft_path(draft)
    get invoice_draft_path(draft)
    assert_response :success
    assert_select "form[action=?]", seller_invoice_draft_versions_path(draft), count: 0
    get invoice_draft_version_path(draft, version)
    assert_response :success
    get invoice_draft_version_path(draft, version, format: :pdf)
    assert_response :success
    get delivery_note_path(@note, format: :pdf)
    assert_response :not_found
    post seller_invoice_draft_versions_path(draft), params: { generation_key: "buyer-generate" }
    assert_response :not_found
    ActsAsTenant.with_tenant(@shop) { @access.update!(revoked_at: Time.current) }
    get invoice_draft_version_path(draft, version)
    assert_response :not_found
    get invoice_draft_version_path(draft, version, format: :pdf)
    assert_response :not_found
    get order_path(@order)
    assert_response :success
  end

  test "mixed-account preparations never expose another account's orders even to a billing contact" do
    other = User.create!(email_address: "other-invoice@example.com", password: "password", email_verified_at: Time.current)
    draft = version = nil
    ActsAsTenant.with_tenant(@shop) do
      @customer.professional_customer_accesses.create!(shop: @shop, user: other, can_order: true, can_view_invoice_drafts: true)
      @access.update!(can_view_invoice_drafts: true)
      other_session = other.sessions.create!
      Current.session = other_session
      cart = Cart.create!(user: other, professional_customer: @customer)
      cart.cart_items.create!(product: @product, quantity: 1)
      preview = OrderSubmission.prepare!(actor: other, cart_id: cart.id, slot_id: @slot.id)
      order = OrderSubmission.call(actor: other, accepted_token: preview.fetch(:token))
      deliver_professional_order(order)
      draft = InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id, month: @month,
        note_ids: [], key: "mixed", all_available: true)
      version = InvoiceDraftWorkflow.generate!(actor: @seller, draft_id: draft.id, key: "mixed")
    end
    [ @buyer, other ].each do |user|
      sign_in_as(user)
      get invoice_drafts_path
      assert_select "a[href=?]", invoice_draft_path(draft), count: 0
      get invoice_draft_path(draft)
      assert_response :not_found
      get invoice_draft_version_path(draft, version, format: :pdf)
      assert_response :not_found
    end
    sign_in_as(@seller)
    get invoice_draft_version_path(draft, version, format: :pdf)
    assert_response :success
  end

  test "foreign shop identity parameters and direct document requests stay isolated" do
    draft, version = create_draft
    @buyer.update!(seller: true)
    application = SellerApplication.create!(user: @buyer, status: "accepted")
    Shop.create!(user: @buyer, seller_application: application, name: "Other seller")
    sign_in_as(@buyer)
    get invoice_draft_path(draft)
    assert_response :not_found
    get invoice_draft_version_path(draft, version, format: :pdf)
    assert_response :not_found
    get new_seller_professional_customer_invoice_draft_path(@customer)
    assert_response :not_found
    post seller_invoice_draft_versions_path(draft), params: { generation_key: "intruder" }
    assert_response :not_found
    post seller_invoice_draft_abandonment_path(draft)
    assert_response :not_found
    get delivery_note_path(@note, format: :pdf)
    assert_response :not_found
    assert_equal "generated", ActsAsTenant.with_tenant(@shop) { draft.reload.status }
  end

  test "invalid month and duplicate selections report errors without partial documents" do
    sign_in_as(@seller)
    get new_seller_professional_customer_invoice_draft_path(@customer), params: { month: "2026-99" }
    assert_redirected_to seller_professional_customer_path(@customer)
    post seller_professional_customer_invoice_drafts_path(@customer),
      params: { invoice_draft: { month: @month, delivery_note_ids: [ @note.id, @note.id ], preparation_key: "duplicate" } }
    assert_redirected_to new_seller_professional_customer_invoice_draft_path(@customer)
    follow_redirect!
    assert_includes response.body, I18n.t("invoicing.invalid_selection")
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { InvoiceDraft.count }
  end

  test "PDF generation failures are explicit and cannot record a successful version" do
    sign_in_as(@seller)
    draft = ActsAsTenant.with_tenant(@shop) do
      Current.session = @seller_session
      snapshot = @note.snapshot.deep_dup
      snapshot["professional"]["name"] = "学校"
      @note.update_columns(snapshot: snapshot)
      InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id, month: @month,
        note_ids: [ @note.id ], key: "unsupported")
    end
    Current.reset
    post seller_invoice_draft_versions_path(draft), params: { generation_key: "unsupported" }
    assert_redirected_to invoice_draft_path(draft)
    follow_redirect!
    assert_includes response.body, I18n.t("invoicing.pdf_unsupported")
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "preparing", draft.reload.status
      assert_empty draft.invoice_draft_versions
      assert_equal [ "prepare" ], draft.invoice_draft_events.pluck(:action)
    end
    get delivery_note_path(@note, format: :pdf)
    assert_redirected_to delivery_note_path(@note)
    follow_redirect!
    assert_includes response.body, I18n.t("invoicing.pdf_unsupported")
    assert_includes response.body, "学校"
  end

  private
    def create_draft
      ActsAsTenant.with_tenant(@shop) do
        Current.session = @seller_session
        draft = InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id, month: @month, note_ids: [ @note.id ], key: "prepare")
        version = InvoiceDraftWorkflow.generate!(actor: @seller, draft_id: draft.id, key: "version")
        [ draft, version ]
      end
    ensure
      Current.reset
    end
end
