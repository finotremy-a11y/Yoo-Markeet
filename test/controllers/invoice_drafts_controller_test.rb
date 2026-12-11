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

  test "invoice-only staff and buyers can read drafts without inaccessible sources or totals" do
    draft, version = create_draft
    original = version.snapshot.deep_dup
    staff, = create_invoice_staff(%w[professional_customers invoice_drafts])
    ActsAsTenant.with_tenant(@shop) { @access.update!(can_view_invoice_drafts: true, can_view_deliveries: false) }

    [ staff, @buyer ].each do |user|
      sign_in_as(user)
      [ invoice_draft_path(draft), invoice_draft_version_path(draft, version) ].each do |path|
        get path
        assert_response :success
        assert_not_includes response.body, I18n.t("invoicing.note_reference", id: @note.id)
        assert_not_includes response.body, "Pommes"
        assert_not_includes response.body, Money.new(352, "EUR").format
        assert_includes response.body, I18n.t("invoicing.masked_sources")
      end
      get invoice_draft_version_path(draft, version, format: :pdf)
      assert_response :success
      text = PDF::Reader.new(StringIO.new(response.body)).pages.map(&:text).join
      assert_not_includes text, I18n.t("invoicing.note_reference", id: @note.id)
      assert_not_includes text, "Pommes"
      assert_not_includes text, Money.new(352, "EUR").format
      assert_includes text, I18n.t("invoicing.masked_sources")
      assert_equal original, ActsAsTenant.with_tenant(@shop) { version.reload.snapshot }
    end
  end

  test "invoice-only staff cannot select or submit an inaccessible source" do
    staff, = create_invoice_staff(%w[professional_customers invoice_drafts])
    sign_in_as(staff)
    get new_seller_professional_customer_invoice_draft_path(@customer), params: { month: @month }
    assert_response :success
    assert_select "input[name='invoice_draft[delivery_note_ids][]'][value=?]", @note.id.to_s, count: 0
    assert_select "a[href=?]", delivery_note_path(@note), count: 0
    assert_not_includes response.body, I18n.t("invoicing.note_reference", id: @note.id)

    [ { all_available: "1" }, { delivery_note_ids: [ @note.id.to_s ] } ].each_with_index do |selection, index|
      post seller_professional_customer_invoice_drafts_path(@customer),
        params: { invoice_draft: { month: @month, preparation_key: "denied-#{index}" }.merge(selection) }
      assert_redirected_to new_seller_professional_customer_invoice_draft_path(@customer)
      assert_equal I18n.t("invoicing.invalid_selection"), flash[:alert]
      assert_equal 0, ActsAsTenant.with_tenant(@shop) { InvoiceDraft.count }
    end
  end

  test "mixed staff buyer access hides the other source and all global totals" do
    draft = version = other_note = nil
    ActsAsTenant.with_tenant(@shop) do
      @access.update!(can_view_deliveries: true)
      membership = ShopStaffMembership.create!(user: @buyer, accepted_at: Time.current)
      %w[professional_customers invoice_drafts].each do |permission|
        membership.permissions.create!(permission: permission, granted_by: @seller, granted_at: Time.current)
      end
      other = User.create!(email_address: "mixed-invoice@example.test", password: "password", email_verified_at: Time.current)
      @customer.professional_customer_accesses.create!(shop: @shop, user: other, can_order: true)
      @product.update!(name: "Poires secretes")
      Current.session = other.sessions.create!
      cart = Cart.create!(user: other, professional_customer: @customer)
      cart.cart_items.create!(product: @product, quantity: 1)
      preview = OrderSubmission.prepare!(actor: other, cart_id: cart.id, slot_id: @slot.id)
      order = OrderSubmission.call(actor: other, accepted_token: preview.fetch(:token))
      deliver_professional_order(order)
      other_note = order.reload.delivery_note
      Current.session = @seller_session
      draft = InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id, month: @month,
        note_ids: [], key: "mixed-visible", all_available: true)
      version = InvoiceDraftWorkflow.generate!(actor: @seller, draft_id: draft.id, key: "mixed-visible")
    end
    original = version.snapshot.deep_dup
    sign_in_as(@buyer)
    get invoice_draft_version_path(draft, version)
    assert_response :success
    assert_includes response.body, I18n.t("invoicing.note_reference", id: @note.id)
    assert_not_includes response.body, I18n.t("invoicing.note_reference", id: other_note.id)
    assert_not_includes response.body, "Poires secretes"
    assert_select "p.font-semibold", text: /#{Regexp.escape(I18n.t("orders.total"))}/, count: 0
    assert_includes response.body, I18n.t("invoicing.masked_sources")
    get invoice_draft_version_path(draft, version, format: :pdf)
    assert_response :success
    text = PDF::Reader.new(StringIO.new(response.body)).pages.map(&:text).join
    assert_includes text, I18n.t("invoicing.note_reference", id: @note.id)
    assert_not_includes text, I18n.t("invoicing.note_reference", id: other_note.id)
    assert_not_includes text, "Poires secretes"
    assert_includes text, I18n.t("invoicing.masked_sources")
    assert_equal original, ActsAsTenant.with_tenant(@shop) { version.reload.snapshot }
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

  test "switching shops removes the seller's direct access to the first shop's PDFs" do
    draft, version = create_draft
    other_owner = User.create!(email_address: "pdf-context-owner@example.com", password: "password",
      email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: other_owner, status: "accepted")
    other_shop = Shop.create!(user: other_owner, seller_application: application, name: "Autre boutique")
    ActsAsTenant.with_tenant(other_shop) do
      membership = ShopStaffMembership.create!(user: @seller, accepted_at: Time.current)
      membership.permissions.create!(permission: "catalog", granted_by: other_owner, granted_at: Time.current)
    end
    sign_in_as(@seller)
    patch shop_selection_path, params: { shop_selection: { shop_id: @shop.id, version: 0 } }
    assert_response :see_other
    get invoice_draft_version_path(draft, version, format: :pdf)
    assert_response :success
    patch shop_selection_path, params: { shop_selection: { shop_id: other_shop.id, version: 2 } }
    assert_response :see_other
    get invoice_draft_version_path(draft, version, format: :pdf)
    assert_response :not_found
    get delivery_note_path(@note, format: :pdf)
    assert_response :not_found
  end

  test "staff with invoice and delivery permissions can prepare generate download and abandon audited drafts" do
    staff, = create_invoice_staff(%w[professional_customers invoice_drafts deliveries])
    sign_in_as(staff)
    get seller_professional_customer_path(@customer)
    assert_response :success
    assert_select "a[href=?]", new_seller_professional_customer_invoice_draft_path(@customer)
    get new_seller_professional_customer_invoice_draft_path(@customer), params: { month: @month }
    assert_response :success
    post seller_professional_customer_invoice_drafts_path(@customer),
      params: { invoice_draft: { month: @month, delivery_note_ids: [ @note.id ], preparation_key: "staff-prepare" } }
    draft = ActsAsTenant.with_tenant(@shop) { InvoiceDraft.sole }
    assert_redirected_to invoice_draft_path(draft)
    get invoice_drafts_path
    assert_select "a[href=?]", invoice_draft_path(draft)
    post seller_invoice_draft_versions_path(draft), params: { generation_key: "staff-generation" }
    version = ActsAsTenant.with_tenant(@shop) { draft.invoice_draft_versions.sole }
    assert_redirected_to invoice_draft_version_path(draft, version)
    get invoice_draft_version_path(draft, version, format: :pdf)
    assert_response :success
    assert_equal "application/pdf", response.media_type
    assert_equal "no-store", response.headers["Cache-Control"]
    post seller_invoice_draft_abandonment_path(draft)
    assert_redirected_to invoice_draft_path(draft)
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "abandoned", draft.reload.status
      assert_equal [ [ "prepare", staff.id ], [ "generate", staff.id ], [ "abandon", staff.id ] ],
        draft.invoice_draft_events.order(:id).pluck(:action, :actor_id)
    end
  end

  test "professional access alone and an incomplete invoice grant cannot reach drafts or direct PDFs" do
    draft, version = create_draft
    staff, membership = create_invoice_staff(%w[professional_customers])
    sign_in_as(staff)
    get seller_professional_customer_path(@customer)
    assert_response :success
    get invoice_draft_path(draft)
    assert_response :not_found
    get invoice_draft_version_path(draft, version, format: :pdf)
    assert_response :not_found
    post seller_invoice_draft_versions_path(draft), params: { generation_key: "denied" }
    assert_response :not_found

    ActsAsTenant.with_tenant(@shop) do
      membership.permissions.create!(permission: "invoice_drafts", granted_by: @seller, granted_at: Time.current)
      membership.permissions.where(permission: "professional_customers").delete_all
      assert_not ShopAccess.for(user: staff, shop: @shop).allows?("invoice_drafts")
      Current.session = staff.sessions.create!
      assert_raises(Pundit::NotAuthorizedError) do
        InvoiceDraftWorkflow.generate!(actor: staff, draft_id: draft.id, key: "direct-incomplete")
      end
    end
    Current.reset
    get seller_professional_customers_path
    assert_response :not_found
    get invoice_draft_version_path(draft, version, format: :pdf)
    assert_response :not_found
    post seller_invoice_draft_versions_path(draft), params: { generation_key: "incomplete" }
    assert_response :not_found
    assert_equal 1, ActsAsTenant.with_tenant(@shop) { draft.invoice_draft_versions.count }
  end

  test "an authorized collaborator of another shop cannot access professional records or direct PDFs" do
    draft, version = create_draft
    owner = User.create!(email_address: "other-invoice-owner@example.com", password: "password",
      email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: owner, status: "accepted")
    other_shop = Shop.create!(user: owner, seller_application: application, name: "Autre boutique")
    staff = User.create!(email_address: "other-invoice-staff@example.com", password: "password", email_verified_at: Time.current)
    ActsAsTenant.with_tenant(other_shop) do
      membership = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      %w[professional_customers invoice_drafts].each do |permission|
        membership.permissions.create!(permission:, granted_by: owner, granted_at: Time.current)
      end
    end
    sign_in_as(staff)
    get seller_professional_customers_path
    assert_response :success
    assert_not_includes response.body, @customer.name
    get seller_professional_customer_path(@customer)
    assert_response :not_found
    get invoice_draft_path(draft)
    assert_response :not_found
    get invoice_draft_version_path(draft, version, format: :pdf)
    assert_response :not_found
    post seller_invoice_draft_versions_path(draft), params: { generation_key: "foreign-shop" }
    assert_response :not_found
    assert_equal 1, ActsAsTenant.with_tenant(@shop) { draft.invoice_draft_versions.count }
  end

  test "revoked invoice access denies a direct PDF and a previously opened submission" do
    draft, version = create_draft
    staff, membership = create_invoice_staff(%w[professional_customers invoice_drafts])
    sign_in_as(staff)
    get invoice_draft_path(draft)
    assert_response :success
    get invoice_draft_version_path(draft, version, format: :pdf)
    assert_response :success
    Current.session = @seller_session
    ShopStaffWorkflow.new(actor: @seller, shop: @shop).update_permissions!(membership.id, %w[professional_customers])
    Current.reset
    before = ActsAsTenant.with_tenant(@shop) { [ draft.reload.attributes, draft.invoice_draft_events.count ] }
    get invoice_draft_version_path(draft, version, format: :pdf)
    assert_response :not_found
    post seller_invoice_draft_versions_path(draft), params: { generation_key: "revoked" }
    assert_response :not_found
    post seller_invoice_draft_abandonment_path(draft)
    assert_response :not_found
    assert_equal 1, ActsAsTenant.with_tenant(@shop) { draft.invoice_draft_versions.count }
    assert_equal before, ActsAsTenant.with_tenant(@shop) { [ draft.reload.attributes, draft.invoice_draft_events.count ] }
    get seller_professional_customer_path(@customer)
    assert_response :success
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
    def create_invoice_staff(permissions)
      staff = User.create!(email_address: "invoice-staff@example.com", password: "password", email_verified_at: Time.current)
      membership = ActsAsTenant.with_tenant(@shop) do
        membership = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
        permissions.each { membership.permissions.create!(permission: _1, granted_by: @seller, granted_at: Time.current) }
        membership
      end
      [ staff, membership ]
    end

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
