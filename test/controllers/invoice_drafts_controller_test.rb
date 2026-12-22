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

  test "incomplete source is visible with reasons and cannot be submitted" do
    sign_in_as(@seller)
    get new_seller_professional_customer_invoice_draft_path(@customer), params: { month: @month }
    assert_response :success
    assert_select "input#note_#{@note.id}[disabled]"
    assert_select "li", text: I18n.t("invoicing.source_errors.unknown_price_basis")
    assert_select "li", text: I18n.t("invoicing.source_errors.fee_attachment_unverified")
    assert_includes response.body, @product.name

    post seller_professional_customer_invoice_drafts_path(@customer),
      params: { invoice_draft: { month: @month, delivery_note_ids: [ @note.id ], preparation_key: "incomplete" } }
    assert_redirected_to new_seller_professional_customer_invoice_draft_path(@customer, month: @month)
    follow_redirect!
    assert_includes response.body, ERB::Util.html_escape(I18n.t("invoicing.source_errors.unknown_price_basis"))
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { InvoiceDraft.count }
  end

  test "incomplete source reasons remain hidden from invoice staff without delivery access" do
    staff, = create_invoice_staff(%w[professional_customers invoice_drafts])
    sign_in_as(staff)

    get new_seller_professional_customer_invoice_draft_path(@customer), params: { month: @month }
    assert_response :success
    assert_select "input#note_#{@note.id}", count: 0
    assert_not_includes response.body, I18n.t("invoicing.source_errors.unknown_price_basis")
    assert_not_includes response.body, I18n.t("invoicing.source_errors.fee_attachment_unverified")

    [ { delivery_note_ids: [ @note.id.to_s ] }, { all_available: "1" } ].each_with_index do |selection, index|
      post seller_professional_customer_invoice_drafts_path(@customer),
        params: { invoice_draft: { month: @month, preparation_key: "incomplete-denied-#{index}" }.merge(selection) }
      assert_redirected_to new_seller_professional_customer_invoice_draft_path(@customer)
      assert_equal I18n.t("invoicing.invalid_selection"), flash[:alert]
      assert_equal 0, ActsAsTenant.with_tenant(@shop) { InvoiceDraftDelivery.count }
    end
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

class InvoiceDraftReviewControllerTest < ActionDispatch::IntegrationTest
  include ProfessionalScenarioHelper

  setup do
    build_professional_scenario
    ActsAsTenant.with_tenant(@shop) do
      @product.update!(tax_rate_percent: BigDecimal("5.5"), tax_treatment: "taxable")
      @product.price_rules.active.each { |rule| rule.update!(superseded_at: Time.current) }
      [ [ nil, 200 ], [ "professional", 151 ] ].each do |customer_type, price|
        @product.price_rules.create!(shop: @shop, created_by: @seller, customer_type: customer_type,
          price_cents: price, price_basis: "ht", gross_unit_ht_cents: price)
      end

      point = FulfillmentPoint.create!(name: "Ferme sans frais", mode: "pickup", location: "Cour", fee_cents: 0)
      @slot = point.fulfillment_slots.create!(shop: @shop, starts_at: 2.days.from_now,
        ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 10)
      order = submit_professional_order
      deliver_professional_order(order)
      @note = order.reload.delivery_note
      Current.session = @seller_session
      @draft = InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id,
        month: @note.delivered_at.in_time_zone("Paris").strftime("%Y-%m"), note_ids: [ @note.id ], key: "review")
    end
    Current.reset
  end

  teardown { Current.reset }

  test "review displays accessible source details without exposing masked sources or generating a version" do
    original = @note.snapshot.deep_dup
    sign_in_as(@seller)
    get invoice_draft_path(@draft)
    assert_response :success
    assert_select "details" do
      assert_select "p", text: /#{Regexp.escape(@product.name)}/
    end
    assert_select "p", text: I18n.t("invoicing.source_fiscal_notice")
    assert_includes response.body, I18n.t("invoicing.source_totals.total_cents")
    assert_includes response.body, "BROUILLON — NON ÉMIS"

    staff = User.create!(email_address: "review-staff@example.com", password: "password", email_verified_at: Time.current)
    ActsAsTenant.with_tenant(@shop) do
      membership = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      %w[professional_customers invoice_drafts].each do |permission|
        membership.permissions.create!(permission: permission, granted_by: @seller, granted_at: Time.current)
      end
    end
    sign_in_as(staff)
    get invoice_draft_path(@draft)
    assert_response :success
    assert_includes response.body, I18n.t("invoicing.masked_sources")
    assert_not_includes response.body, @product.name
    assert_not_includes response.body, I18n.t("invoicing.note_reference", id: @note.id)
    assert_select "details", count: 0
    ActsAsTenant.with_tenant(@shop) do
      assert_equal original, @note.reload.snapshot
      assert_equal 0, @draft.invoice_draft_versions.count
      assert_equal 0, BillingDocument.count
    end
  end
end

class InvoiceDraftPaginationControllerTest < ActionDispatch::IntegrationTest
  include ProfessionalScenarioHelper

  setup do
    build_professional_scenario
    ActsAsTenant.with_tenant(@shop) do
      @product.update!(tax_rate_percent: BigDecimal("5.5"), tax_treatment: "taxable")
      @product.price_rules.active.each { |rule| rule.update!(superseded_at: Time.current) }
      [ [ nil, 200 ], [ "professional", 151 ] ].each do |customer_type, price|
        @product.price_rules.create!(shop: @shop, created_by: @seller, customer_type: customer_type,
          price_cents: price, price_basis: "ht", gross_unit_ht_cents: price)
      end

      point = FulfillmentPoint.create!(name: "Ferme sans frais", mode: "pickup", location: "Cour", fee_cents: 0)
      @slot = point.fulfillment_slots.create!(shop: @shop, starts_at: 2.days.from_now,
        ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 30)
      ProductInventory.adjust!(product: @product, quantity: 100, movement_type: "receipt", reason: "Synthetic", actor: @seller)
      @note = create_delivery_note
    end
    @month = @note.delivered_at.in_time_zone("Paris").strftime("%Y-%m")
    Current.reset
  end

  teardown { Current.reset }

  test "complete multi page preview preparation and filtered list remain unissued" do
    notes, issuer, other_customer_draft, other_month_draft = ActsAsTenant.with_tenant(@shop) do
      created_notes = [ @note ] + Array.new(20) { create_delivery_note }
      billing_issuer = BillingIssuer.create!(shop: @shop, legal_reference: SecureRandom.uuid,
        legal_identity: { "name" => "Synthetic issuer" })
      BillingIssuerShop.create!(shop: @shop, billing_issuer: billing_issuer)
      other_customer = ProfessionalCustomer.create!(name: "Autre client")
      other_draft = InvoiceDraft.create!(professional_customer: other_customer,
        month: Date.strptime("#{@month}-01", "%Y-%m-%d"), preparation_key: "acceptance-other-customer")
      next_month = InvoiceDraft.create!(professional_customer: @customer,
        month: Date.strptime("#{@month}-01", "%Y-%m-%d").next_month, preparation_key: "acceptance-other-month")
      [ created_notes, billing_issuer, other_draft, next_month ]
    end
    other_owner = User.create!(email_address: "acceptance-other-shop@example.test", password: "password",
      email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: other_owner, status: "accepted")
    other_shop = Shop.create!(user: other_owner, seller_application: application, name: "Autre boutique")
    foreign_draft = ActsAsTenant.with_tenant(other_shop) do
      customer = ProfessionalCustomer.create!(name: @customer.name)
      InvoiceDraft.create!(professional_customer: customer,
        month: Date.strptime("#{@month}-01", "%Y-%m-%d"), preparation_key: "acceptance-foreign")
    end
    issuer_number = ActsAsTenant.with_tenant(@shop) { issuer.reload.next_number }
    assert_instance_of ActiveJob::QueueAdapters::TestAdapter, ActiveJob::Base.queue_adapter
    assert_equal :test, ActionMailer::Base.delivery_method
    mail_jobs = ActiveJob::Base.queue_adapter.enqueued_jobs.count { |job| job[:job] == ActionMailer::MailDeliveryJob }
    deliveries = ActionMailer::Base.deliveries.size
    emails = ActsAsTenant.without_tenant { BillingEmailDelivery.count }
    ids = [ notes.first.id.to_s, notes.last.id.to_s ]

    sign_in_as(@seller)
    get new_seller_professional_customer_invoice_draft_path(@customer), params: { month: @month }
    assert_response :success
    assert_select "button[name='invoice_draft[target_page]'][value='2']"
    post seller_professional_customer_invoice_drafts_path(@customer), params: {
      invoice_draft: { month: @month, current_page: "1", target_page: "2", delivery_note_ids: [ ids.first ] }
    }
    assert_response :success
    assert_select "input[type=hidden][name='invoice_draft[delivery_note_ids][]'][value=?]", ids.first
    assert_select "input#note_#{ids.last}:not([disabled])"
    post seller_professional_customer_invoice_drafts_path(@customer), params: {
      invoice_draft: { month: @month, current_page: "2", target_page: "1", delivery_note_ids: ids }
    }
    assert_response :success
    ids.each { |id| assert_select "input[name='invoice_draft[reviewed_note_ids][]'][value=?]", id }
    assert_select "details[open]", count: 2
    assert_select "details[open] p", text: /#{Regexp.escape(@product.name)}/, count: 2
    total = notes.first.snapshot.fetch("total_cents") + notes.last.snapshot.fetch("total_cents")
    assert_includes response.body, I18n.t("invoicing.selection_total", basis: "HT", amount: Money.new(total, "EUR").format)
    assert_includes response.body, I18n.t("invoicing.delivery_proof_unverified")
    post seller_professional_customer_invoice_drafts_path(@customer), params: {
      invoice_draft: { month: @month, preparation_key: "acceptance-v1", reviewed: "1",
        reviewed_note_ids: ids, delivery_note_ids: ids }
    }
    draft = ActsAsTenant.with_tenant(@shop) { InvoiceDraft.find_by!(preparation_key: "acceptance-v1") }
    assert_redirected_to invoice_draft_path(draft)
    assert_equal ids.map(&:to_i).sort, ActsAsTenant.with_tenant(@shop) { draft.delivery_notes.pluck(:id).sort }
    assert_equal "preparing", draft.status
    follow_redirect!
    assert_response :success
    assert_includes response.body, I18n.t("professionals.draft_notice")
    assert_includes response.body, I18n.t("invoicing.delivery_proof_unverified")
    get invoice_drafts_path, params: { seller_view: "1", customer: @customer.name, month: @month }
    assert_response :success
    assert_select "a[href=?]", invoice_draft_path(draft)
    [ other_customer_draft, other_month_draft, foreign_draft ].each do |excluded|
      assert_select "a[href=?]", invoice_draft_path(excluded), count: 0
    end
    assert_includes response.body, I18n.t("invoicing.list_test_notice")
    assert_includes response.body, I18n.t("invoicing.states.preparing")

    staff = User.create!(email_address: "acceptance-staff@example.test", password: "password", email_verified_at: Time.current)
    ActsAsTenant.with_tenant(@shop) { ShopStaffMembership.create!(user: staff, accepted_at: Time.current) }
    sign_in_as(staff)
    get invoice_drafts_path, params: { seller_view: "1" }
    assert_response :not_found
    assert_select "a[href=?]", invoice_draft_path(draft), count: 0
    ActsAsTenant.without_tenant do
      assert_equal 0, BillingDocument.count
      assert_equal emails, BillingEmailDelivery.count
    end
    ActsAsTenant.with_tenant(@shop) do
      assert_equal issuer_number, issuer.reload.next_number
      assert_empty draft.invoice_draft_versions
    end
    assert_equal deliveries, ActionMailer::Base.deliveries.size
    assert_equal mail_jobs, ActiveJob::Base.queue_adapter.enqueued_jobs.count { |job| job[:job] == ActionMailer::MailDeliveryJob }
  end

  test "previewed source stays unchanged through preparation after catalog changes" do
    sign_in_as(@seller)
    original = ActsAsTenant.with_tenant(@shop) { @note.reload.snapshot.deep_dup }
    item = original.fetch("items").sole
    ids = [ @note.id.to_s ]
    post seller_professional_customer_invoice_drafts_path(@customer), params: {
      invoice_draft: { month: @month, current_page: "1", target_page: "1", delivery_note_ids: ids }
    }
    assert_response :success
    assert_select "details[open]" do
      assert_select "p", text: /#{Regexp.escape(item.fetch("product_name"))}/
      assert_select "p", text: /#{Regexp.escape(ExactQuantity.format(item.fetch("quantity")))}/
      assert_select "p", text: /#{Regexp.escape(Money.new(item.fetch("unit_price_cents"), "EUR").format)}/
      assert_select "p", text: /#{Regexp.escape(Money.new(item.fetch("line_total_cents"), "EUR").format)}/
    end
    assert_includes response.body, I18n.t("invoicing.selection_total", basis: "HT",
      amount: Money.new(original.fetch("total_cents"), "EUR").format)
    assert_select "input[name='invoice_draft[reviewed_note_ids][]'][value=?]", @note.id.to_s

    ActsAsTenant.with_tenant(@shop) do
      changed = original.deep_dup
      changed.fetch("items").first["product_name"] = "Produit modifié"
      assert_raises(ActiveRecord::RecordNotSaved) { @note.update!(snapshot: changed) }
      assert_equal original, @note.reload.snapshot
      @product.update!(name: "Nouveau nom catalogue")
      @customer.update!(name: "Nouveau nom client")
    end
    post seller_professional_customer_invoice_drafts_path(@customer), params: {
      invoice_draft: { month: @month, preparation_key: "preview-source-identity", reviewed: "1",
        reviewed_note_ids: ids, delivery_note_ids: ids }
    }
    draft = ActsAsTenant.with_tenant(@shop) { InvoiceDraft.sole }
    assert_redirected_to invoice_draft_path(draft)
    ActsAsTenant.with_tenant(@shop) do
      source = draft.delivery_notes.sole
      assert_equal @note.id, source.id
      assert_equal original, source.snapshot
      assert_empty InvoiceDraftSourceCheck.note_reasons(source)
      assert_equal 1, draft.invoice_draft_deliveries.where(released_at: nil).count
      assert_empty draft.invoice_draft_versions
      assert_equal 0, BillingDocument.count
    end
  end

  test "preview refreshes a changed manual selection before preparation" do
    second = ActsAsTenant.with_tenant(@shop) { create_delivery_note }
    sign_in_as(@seller)
    post seller_professional_customer_invoice_drafts_path(@customer), params: {
      invoice_draft: { month: @month, current_page: "1", target_page: "1", delivery_note_ids: [ @note.id.to_s ] }
    }
    assert_response :success
    assert_select "details[open]", text: /#{Regexp.escape(@product.name)}/
    assert_select "input[name='invoice_draft[reviewed_note_ids][]'][value=?]", @note.id.to_s

    ids = [ @note.id.to_s, second.id.to_s ]
    post seller_professional_customer_invoice_drafts_path(@customer), params: {
      invoice_draft: { month: @month, preparation_key: "preview-manual", reviewed: "1",
        reviewed_note_ids: [ @note.id.to_s ], delivery_note_ids: ids }
    }
    assert_response :success
    assert_select "input[name='invoice_draft[reviewed_note_ids][]']", count: 2
    assert_includes response.body, I18n.t("invoicing.selection_updated_review")
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { InvoiceDraft.count }

    post seller_professional_customer_invoice_drafts_path(@customer), params: {
      invoice_draft: { month: @month, preparation_key: "preview-manual", reviewed: "1",
        reviewed_note_ids: ids, delivery_note_ids: ids }
    }
    draft = ActsAsTenant.with_tenant(@shop) { InvoiceDraft.sole }
    assert_redirected_to invoice_draft_path(draft)
    assert_equal ids.map(&:to_i).sort, ActsAsTenant.with_tenant(@shop) { draft.delivery_notes.pluck(:id).sort }
    assert_equal "selected", draft.selection_mode
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { BillingDocument.count }
  end

  test "month preview refuses changed availability before preparing the reviewed month" do
    sign_in_as(@seller)
    post seller_professional_customer_invoice_drafts_path(@customer), params: {
      invoice_draft: { month: @month, preview_month: "1" }
    }
    assert_response :success
    assert_select "h2", text: I18n.t("invoicing.month_preview")
    assert_select "details[open]", text: /#{Regexp.escape(@product.name)}/
    assert_select "button[name='invoice_draft[all_available]'][value='1']:not([disabled])"

    second = ActsAsTenant.with_tenant(@shop) { create_delivery_note }
    first_ids = [ @note.id.to_s ]
    post seller_professional_customer_invoice_drafts_path(@customer), params: {
      invoice_draft: { month: @month, preparation_key: "preview-month", all_available: "1",
        reviewed: "1", reviewed_note_ids: first_ids, delivery_note_ids: first_ids }
    }
    assert_redirected_to new_seller_professional_customer_invoice_draft_path(@customer)
    assert_equal I18n.t("invoicing.invalid_selection"), flash[:alert]
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { InvoiceDraft.count }
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { InvoiceDraftDelivery.count }

    post seller_professional_customer_invoice_drafts_path(@customer), params: {
      invoice_draft: { month: @month, preview_month: "1" }
    }
    assert_response :success
    assert_select "input[name='invoice_draft[reviewed_note_ids][]']", count: 2
    ids = [ @note.id.to_s, second.id.to_s ]
    post seller_professional_customer_invoice_drafts_path(@customer), params: {
      invoice_draft: { month: @month, preparation_key: "preview-month", all_available: "1",
        reviewed: "1", reviewed_note_ids: ids, delivery_note_ids: ids }
    }
    draft = ActsAsTenant.with_tenant(@shop) { InvoiceDraft.sole }
    assert_redirected_to invoice_draft_path(draft)
    assert_equal "month", draft.selection_mode
    assert_equal ids.map(&:to_i).sort, ActsAsTenant.with_tenant(@shop) { draft.delivery_notes.pluck(:id).sort }
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { BillingDocument.count }
  end

  test "month preview excludes reserved notes and explains why" do
    available = ActsAsTenant.with_tenant(@shop) { create_delivery_note }
    ActsAsTenant.with_tenant(@shop) do
      Current.session = @seller_session
      InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id, month: @month,
        note_ids: [ @note.id ], key: "preview-reserved")
    end
    Current.reset
    sign_in_as(@seller)
    post seller_professional_customer_invoice_drafts_path(@customer), params: {
      invoice_draft: { month: @month, preview_month: "1" }
    }
    assert_response :success
    assert_select "input[name='invoice_draft[reviewed_note_ids][]'][value=?]", available.id.to_s
    assert_select "input[name='invoice_draft[reviewed_note_ids][]'][value=?]", @note.id.to_s, count: 0
    assert_select "input#note_#{@note.id}[disabled]"
    assert_select "li", text: I18n.t("invoicing.source_errors.already_selected")
    assert_equal 1, ActsAsTenant.with_tenant(@shop) { InvoiceDraft.count }
  end

  test "month preview refuses sources without delivery permission" do
    staff = User.create!(email_address: "preview-staff@example.com", password: "password", email_verified_at: Time.current)
    ActsAsTenant.with_tenant(@shop) do
      membership = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      %w[professional_customers invoice_drafts].each do |permission|
        membership.permissions.create!(permission: permission, granted_by: @seller, granted_at: Time.current)
      end
    end
    sign_in_as(staff)
    post seller_professional_customer_invoice_drafts_path(@customer), params: {
      invoice_draft: { month: @month, preview_month: "1" }
    }
    assert_redirected_to new_seller_professional_customer_invoice_draft_path(@customer)
    assert_equal I18n.t("invoicing.invalid_selection"), flash[:alert]
    assert_not_includes response.body, @product.name
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { InvoiceDraft.count }
  end

  test "selection survives pages permits removal and remains distinct from the whole month" do
    notes = ActsAsTenant.with_tenant(@shop) { [ @note ] + Array.new(20) { create_delivery_note } }
    first, second, last = notes.first, notes.second, notes.last
    sign_in_as(@seller)
    get new_seller_professional_customer_invoice_draft_path(@customer), params: { month: @month }
    assert_response :success
    assert_select "button[name='invoice_draft[target_page]'][value='2']"

    post seller_professional_customer_invoice_drafts_path(@customer), params: {
      invoice_draft: { month: @month, current_page: "1", target_page: "2", delivery_note_ids: [ first.id.to_s ] }
    }
    assert_response :success
    assert_select "input[type=hidden][name='invoice_draft[delivery_note_ids][]'][value=?]", first.id.to_s
    assert_select "input#note_#{last.id}:not([checked])"

    post seller_professional_customer_invoice_drafts_path(@customer), params: {
      invoice_draft: { month: @month, current_page: "2", target_page: "1", delivery_note_ids: [ first.id.to_s, last.id.to_s ] }
    }
    assert_response :success
    assert_select "input#note_#{first.id}[checked]"
    assert_select "input[type=hidden][name='invoice_draft[delivery_note_ids][]'][value=?]", last.id.to_s

    post seller_professional_customer_invoice_drafts_path(@customer), params: {
      invoice_draft: { month: @month, current_page: "1", remove_id: first.id.to_s, delivery_note_ids: [ last.id.to_s ] }
    }
    assert_response :success
    assert_select "input#note_#{first.id}:not([checked])"
    assert_select "input[type=hidden][name='invoice_draft[delivery_note_ids][]'][value=?]", last.id.to_s

    post seller_professional_customer_invoice_drafts_path(@customer), params: {
      invoice_draft: { month: @month, preparation_key: "pagination-selected", delivery_note_ids: [ second.id.to_s, last.id.to_s ] }
    }
    draft = ActsAsTenant.with_tenant(@shop) { InvoiceDraft.sole }
    assert_redirected_to invoice_draft_path(draft)
    assert_equal [ second.id, last.id ].sort, ActsAsTenant.with_tenant(@shop) { draft.delivery_notes.pluck(:id).sort }
    assert_equal "selected", draft.selection_mode

    post seller_invoice_draft_abandonment_path(draft)
    assert_redirected_to invoice_draft_path(draft)
    post seller_professional_customer_invoice_drafts_path(@customer), params: {
      invoice_draft: { month: @month, preparation_key: "pagination-month", all_available: "1" }
    }
    monthly = ActsAsTenant.with_tenant(@shop) { InvoiceDraft.find_by!(preparation_key: "pagination-month") }
    assert_redirected_to invoice_draft_path(monthly)
    assert_equal "month", monthly.selection_mode
    assert_equal notes.map(&:id).sort, ActsAsTenant.with_tenant(@shop) { monthly.delivery_notes.pluck(:id).sort }
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { BillingDocument.count }
  end

  test "navigation revalidates customer shop and revoked source access without leaking a note" do
    other_customer = ActsAsTenant.with_tenant(@shop) { ProfessionalCustomer.create!(name: "Autre client") }
    sign_in_as(@seller)
    post seller_professional_customer_invoice_drafts_path(other_customer), params: {
      invoice_draft: { month: @month, current_page: "1", target_page: "1", delivery_note_ids: [ @note.id.to_s ] }
    }
    assert_redirected_to new_seller_professional_customer_invoice_draft_path(other_customer)
    assert_equal I18n.t("invoicing.invalid_selection"), flash[:alert]
    post seller_professional_customer_invoice_drafts_path(other_customer), params: {
      invoice_draft: { month: @month, current_page: "1", remove_id: @note.id.to_s }
    }
    assert_redirected_to new_seller_professional_customer_invoice_draft_path(other_customer)
    assert_equal I18n.t("invoicing.invalid_selection"), flash[:alert]
    post seller_professional_customer_invoice_drafts_path(other_customer), params: {
      invoice_draft: { month: @month, preparation_key: "wrong-customer", delivery_note_ids: [ @note.id.to_s ] }
    }
    assert_redirected_to new_seller_professional_customer_invoice_draft_path(other_customer)
    assert_equal I18n.t("invoicing.invalid_selection"), flash[:alert]
    next_month = Date.strptime("#{@month}-01", "%Y-%m-%d").next_month.strftime("%Y-%m")
    [ { month: next_month, ids: [ @note.id.to_s ] },
      { month: @month, ids: [ @note.id.to_s, @note.id.to_s ] },
      { month: @month, ids: @note.id.to_s },
      { month: @month, ids: [ "999999999999999999999999" ] } ].each do |attempt|
      post seller_professional_customer_invoice_drafts_path(@customer), params: {
        invoice_draft: { month: attempt.fetch(:month), current_page: "1", target_page: "1",
          delivery_note_ids: attempt.fetch(:ids) }
      }
      assert_redirected_to new_seller_professional_customer_invoice_draft_path(@customer)
      assert_equal I18n.t("invoicing.invalid_selection"), flash[:alert]
    end
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { InvoiceDraft.count }

    staff = User.create!(email_address: "pagination-staff@example.com", password: "password", email_verified_at: Time.current)
    membership = ActsAsTenant.with_tenant(@shop) do
      record = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      %w[professional_customers invoice_drafts deliveries].each do |permission|
        record.permissions.create!(permission: permission, granted_by: @seller, granted_at: Time.current)
      end
      record
    end
    sign_in_as(staff)
    post seller_professional_customer_invoice_drafts_path(@customer), params: {
      invoice_draft: { month: @month, current_page: "1", target_page: "1", delivery_note_ids: [ @note.id.to_s ] }
    }
    assert_response :success
    assert_select "input#note_#{@note.id}[checked]"
    2.times do
      post seller_professional_customer_invoice_drafts_path(@customer), params: {
        invoice_draft: { month: @month, preparation_key: "staff-replay", delivery_note_ids: [ @note.id.to_s ] }
      }
      assert_redirected_to invoice_draft_path(ActsAsTenant.with_tenant(@shop) { InvoiceDraft.sole })
    end
    ActsAsTenant.with_tenant(@shop) { membership.permissions.find_by!(permission: "deliveries").destroy! }
    post seller_professional_customer_invoice_drafts_path(@customer), params: {
      invoice_draft: { month: @month, current_page: "1", target_page: "1", delivery_note_ids: [ @note.id.to_s ] }
    }
    assert_redirected_to new_seller_professional_customer_invoice_draft_path(@customer)
    assert_equal I18n.t("invoicing.invalid_selection"), flash[:alert]
    assert_not_includes response.body, @product.name
    post seller_professional_customer_invoice_drafts_path(@customer), params: {
      invoice_draft: { month: @month, preparation_key: "staff-replay", delivery_note_ids: [ @note.id.to_s ] }
    }
    assert_redirected_to new_seller_professional_customer_invoice_draft_path(@customer)
    assert_equal I18n.t("invoicing.invalid_selection"), flash[:alert]
    assert_equal 1, ActsAsTenant.with_tenant(@shop) { InvoiceDraft.count }

    owner = User.create!(email_address: "pagination-other@example.com", password: "password", email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: owner, status: "accepted")
    other_shop = Shop.create!(user: owner, seller_application: application, name: "Autre ferme")
    foreign_customer = ActsAsTenant.with_tenant(other_shop) { ProfessionalCustomer.create!(name: "Client autre boutique") }
    sign_in_as(owner)
    post seller_professional_customer_invoice_drafts_path(foreign_customer), params: {
      invoice_draft: { month: @month, current_page: "1", target_page: "1", delivery_note_ids: [ @note.id.to_s ] }
    }
    assert_redirected_to new_seller_professional_customer_invoice_draft_path(foreign_customer)
    assert_equal I18n.t("invoicing.invalid_selection"), flash[:alert]
    post seller_professional_customer_invoice_drafts_path(foreign_customer), params: {
      invoice_draft: { month: @month, preparation_key: "wrong-shop", delivery_note_ids: [ @note.id.to_s ] }
    }
    assert_redirected_to new_seller_professional_customer_invoice_draft_path(foreign_customer)
    assert_equal I18n.t("invoicing.invalid_selection"), flash[:alert]
    assert_equal 0, ActsAsTenant.with_tenant(other_shop) { InvoiceDraft.count }
  end

  test "a selected note reserved meanwhile is signalled and removable without a new draft" do
    sign_in_as(@seller)
    post seller_professional_customer_invoice_drafts_path(@customer), params: {
      invoice_draft: { month: @month, current_page: "1", target_page: "1", delivery_note_ids: [ @note.id.to_s ] }
    }
    assert_response :success
    ActsAsTenant.with_tenant(@shop) do
      Current.session = @seller_session
      InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id, month: @month,
        note_ids: [ @note.id ], key: "reserved-elsewhere")
    end
    Current.reset
    post seller_professional_customer_invoice_drafts_path(@customer), params: {
      invoice_draft: { month: @month, current_page: "1", target_page: "1", delivery_note_ids: [ @note.id.to_s ] }
    }
    assert_response :success
    assert_select "input#note_#{@note.id}[checked][disabled]"
    assert_select "input[type=hidden][name='invoice_draft[delivery_note_ids][]'][value=?]", @note.id.to_s
    assert_select "li", text: I18n.t("invoicing.source_errors.already_selected")
    post seller_professional_customer_invoice_drafts_path(@customer), params: {
      invoice_draft: { month: @month, preparation_key: "stale", delivery_note_ids: [ @note.id.to_s ] }
    }
    assert_redirected_to new_seller_professional_customer_invoice_draft_path(@customer)
    assert_equal I18n.t("invoicing.already_included"), flash[:alert]
    assert_equal 1, ActsAsTenant.with_tenant(@shop) { InvoiceDraft.count }
    post seller_professional_customer_invoice_drafts_path(@customer), params: {
      invoice_draft: { month: @month, current_page: "1", remove_id: @note.id.to_s, delivery_note_ids: [ @note.id.to_s ] }
    }
    assert_response :success
    assert_select "input[type=hidden][name='invoice_draft[delivery_note_ids][]']", count: 0
    assert_select "input#note_#{@note.id}[disabled]:not([checked])"
  end

  private
    def create_delivery_note
      @cart.cart_items.create!(product: @product, quantity: 2) unless @cart.cart_items.exists?
      order = submit_professional_order
      deliver_professional_order(order)
      order.reload.delivery_note
    end
end

class InvoiceDraftSellerListControllerTest < ActionDispatch::IntegrationTest
  include ProfessionalScenarioHelper

  setup do
    build_professional_scenario
    ActsAsTenant.with_tenant(@shop) do
      @other_customer = ProfessionalCustomer.create!(name: "Atelier 100%_local")
      @first = InvoiceDraft.create!(professional_customer: @customer, month: Date.new(2026, 1, 1), preparation_key: "list-first")
      @second = InvoiceDraft.create!(professional_customer: @other_customer, month: Date.new(2026, 1, 1),
        preparation_key: "list-second", status: "generated", version_count: 1)
      @third = InvoiceDraft.create!(professional_customer: @customer, month: Date.new(2026, 2, 1), preparation_key: "list-third")
    end
    owner = User.create!(email_address: "list-other-shop@example.test", password: "password",
      email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: owner, status: "accepted")
    @other_shop = Shop.create!(user: owner, seller_application: application, name: "Autre ferme")
    ActsAsTenant.with_tenant(@other_shop) do
      other_customer = ProfessionalCustomer.create!(name: @customer.name)
      @foreign = InvoiceDraft.create!(professional_customer: other_customer, month: Date.new(2026, 1, 1),
        preparation_key: "list-foreign")
    end
    Current.reset
  end

  teardown { Current.reset }

  test "seller test list filters client and month without inventing invoice states" do
    sign_in_as(@seller)
    get invoice_drafts_path, params: { seller_view: "1", customer: "Cantine", month: "2026-01" }
    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_select "a[href=?]", invoice_draft_path(@first)
    [ @second, @third, @foreign ].each { |draft| assert_select "a[href=?]", invoice_draft_path(draft), count: 0 }
    assert_includes response.body, I18n.t("invoicing.list_test_notice")
    assert_includes response.body, I18n.t("invoicing.states.preparing")
    assert_includes response.body, I18n.t("professionals.draft_notice")

    get invoice_drafts_path, params: { seller_view: "1", customer: "%_", month: "2026-01" }
    assert_response :success
    assert_select "a[href=?]", invoice_draft_path(@second)
    assert_select "a[href=?]", invoice_draft_path(@first), count: 0
    assert_includes response.body, I18n.t("invoicing.states.generated")
    assert_not_includes response.body, "Payée"
    assert_not_includes response.body, "En retard"

    get invoice_drafts_path, params: { seller_view: "1", customer: "inexistant", month: "2026-01" }
    assert_response :success
    assert_includes response.body, I18n.t("invoicing.list_empty")
    assert_select "article", count: 0
    [ { month: "2026-13" }, { customer: "x" * 201 }, { month: [ "2026-01" ] } ].each do |invalid|
      get invoice_drafts_path, params: { seller_view: "1" }.merge(invalid)
      assert_response :bad_request
    end
  end

  test "seller test list paginates without dropping filters" do
    ActsAsTenant.with_tenant(@shop) do
      21.times do |index|
        InvoiceDraft.create!(professional_customer: @customer, month: Date.new(2026, 1, 1),
          preparation_key: "list-page-#{index}")
      end
    end
    sign_in_as(@seller)
    get invoice_drafts_path, params: { seller_view: "1", customer: "Cantine", month: "2026-01" }
    assert_response :success
    assert_select "article", count: 20
    next_page = css_select("nav a[href]").find { |link| link["href"].include?("page=2") }
    assert_not_nil next_page
    assert_includes next_page["href"], "customer=Cantine"
    assert_includes next_page["href"], "month=2026-01"
    assert_includes next_page["href"], "seller_view=1"
    get next_page["href"]
    assert_response :success
    assert_select "article", count: 2
    assert_select "a[href=?]", invoice_draft_path(@foreign), count: 0
  end

  test "seller test list requires shop permission and preserves buyer access to the original list" do
    staff = User.create!(email_address: "list-staff@example.test", password: "password", email_verified_at: Time.current)
    membership = ActsAsTenant.with_tenant(@shop) do
      record = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      %w[professional_customers invoice_drafts].each do |permission|
        record.permissions.create!(permission: permission, granted_by: @seller, granted_at: Time.current)
      end
      record
    end
    sign_in_as(staff)
    get invoice_drafts_path, params: { seller_view: "1" }
    assert_response :success
    assert_select "a[href=?]", invoice_draft_path(@first)
    assert_select "a[href=?]", invoice_draft_path(@foreign), count: 0
    ActsAsTenant.with_tenant(@shop) { membership.permissions.find_by!(permission: "invoice_drafts").destroy! }
    get invoice_drafts_path, params: { seller_view: "1" }
    assert_response :not_found

    ActsAsTenant.with_tenant(@shop) do
      @access.update!(can_view_invoice_drafts: true)
      order = submit_professional_order
      deliver_professional_order(order)
      InvoiceDraftDelivery.create!(shop: @shop, invoice_draft: @first, delivery_note: order.reload.delivery_note)
    end
    Current.reset
    sign_in_as(@buyer)
    get invoice_drafts_path, params: { seller_view: "1" }
    assert_response :not_found
    get invoice_drafts_path
    assert_response :success
    assert_select "a[href=?]", invoice_draft_path(@first)
    assert_select "a[href=?]", invoice_draft_path(@second), count: 0
    assert_select "input[name=customer]", count: 0
  end

  test "seller test list is unavailable without isolated test opt in" do
    sign_in_as(@seller)
    original = ENV.delete("BILLING_ISOLATED_TEST")
    get invoice_drafts_path, params: { seller_view: "1" }
    assert_response :not_found
    get invoice_drafts_path
    assert_response :success
    assert_select "input[name=customer]", count: 0
  ensure
    ENV["BILLING_ISOLATED_TEST"] = original if original
  end

  test "seller dashboard links to the isolated test list" do
    sign_in_as(@seller)
    get seller_dashboard_path
    assert_response :success
    assert_select "a[href=?]", invoice_drafts_path(seller_view: "1")
  end
end
