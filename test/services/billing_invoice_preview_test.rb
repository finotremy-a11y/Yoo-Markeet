require_relative "billing_b2b_delivery_proof_integration_test"

class BillingInvoicePreviewTest < BillingB2bDeliveryProofIntegrationTest
  setup do
    @previous_preview_flags = %w[BILLING_DEFINITIVE_ORIGINAL_ISSUANCE_TEST BILLING_DEFINITIVE_ORIGINAL_TEST].to_h do |name|
      [ name, ENV[name] ]
    end
    @previous_preview_flags.each_key { |name| ENV[name] = "1" }
    record_proof
    proof_view = BillingB2bDeliveryProofWorkflow.read_for_review!(note: @note, request_key: SecureRandom.uuid)
    BillingB2bDeliveryProofWorkflow.verify!(note: @note, view_event_id: proof_view.view_event_id,
      request_key: SecureRandom.uuid)
    @preview_draft = prepare
    @preview_version = generate(@preview_draft)
  end

  teardown do
    @previous_preview_flags&.each do |name, value|
      value.nil? ? ENV.delete(name) : ENV[name] = value
    end
  end

  test "preview_ui_calculates_without_mutation_and_exposes_no_preselected_confirmations" do
    before = issuance_state
    browser = preview_browser(@seller_session)
    browser.get preview_path + "/new"
    assert_equal 200, browser.response.status
    assert_includes browser.response.headers["Cache-Control"], "no-store"
    assert_includes browser.response.body, I18n.t("billing_invoice_preview.issuer_requirements_notice")
    document = Nokogiri::HTML(browser.response.body)
    assert document.at_css("form[action='#{preview_path}'][data-turbo='false']")
    assert_empty document.css("input[type=checkbox]:checked")
    assert document.css("select").all? { |select| select.at_css("option")["value"].blank? }
    assert document.css("input, select").reject { |field| %w[hidden submit].include?(field["type"]) }.all? { |field|
      field["id"].present? && document.at_css("label[for='#{field["id"]}']")
    }

    browser.post preview_path, params: preview_parameters
    assert_equal 200, browser.response.status
    assert_includes browser.response.body, I18n.t("billing_invoice_preview.results")
    assert_includes browser.response.body, I18n.t("billing_invoice_preview.prepare_review")
    assert Nokogiri::HTML(browser.response.body).at_css("form[action$='/billing_review/prepare'][data-turbo='false']")
    assert_equal before, issuance_state
  end

  test "preview_ui_denies_a_non_owner_and_rejects_an_unverified_contract" do
    staff = User.create!(email_address: "preview-staff-#{SecureRandom.hex(6)}@example.test",
      password: "synthetic-password", email_verified_at: Time.current)
    membership = ShopStaffMembership.create!(shop: @shop, user: staff, accepted_at: Time.current)
    %w[professional_customers invoice_drafts].each do |permission|
      membership.permissions.create!(permission:, granted_by: @seller, granted_at: Time.current)
    end
    staff_session = staff.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 1)
    before = issuance_state
    browser = preview_browser(staff_session)
    browser.get preview_path + "/new"
    assert_equal 404, browser.response.status

    browser = preview_browser(@seller_session)
    input = preview_parameters
    input[:billing_invoice_preview][:fresh_produce][:deliveries].first[:contract][:confirmed] = false
    browser.post preview_path, params: input
    assert_equal 422, browser.response.status
    assert_includes browser.response.body, I18n.t("billing_invoice_preview.errors.unknown_contract_due_date")
    assert_equal before, issuance_state
  end

  test "preview_ui_displays_existing_identity_and_only_active_customer_billing_addresses" do
    @customer.professional_addresses.create!(shop: @shop, purpose: "billing",
      address: "Archived synthetic address", archived_at: Time.current)
    before = issuance_state
    browser = preview_browser(@seller_session)
    browser.get preview_path + "/new"

    assert_equal 200, browser.response.status
    assert_includes browser.response.body, "Synthetic issuer"
    assert_includes browser.response.body, I18n.t("billing_invoice_preview.identity_fields.siren")
    assert_includes browser.response.body, @customer.name
    assert_includes browser.response.body, "Synthetic billing address"
    assert_includes browser.response.body, @note.snapshot.dig("professional", "payment_terms")
    assert_not_includes browser.response.body, "Archived synthetic address"
    assert_equal before, issuance_state
  end

  test "preview_ui_does_not_expose_identity_to_another_shop" do
    outsider = User.create!(email_address: "preview-outsider-#{SecureRandom.hex(6)}@example.test",
      password: "synthetic-password", email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: outsider, status: "accepted")
    other_shop = Shop.create!(user: outsider, seller_application: application, name: "Other synthetic shop")
    other_session = outsider.sessions.create!(selected_shop_id: other_shop.id, shop_context_version: 1)
    address = "Private synthetic address #{SecureRandom.hex(16)}"
    @customer.professional_addresses.create!(shop: @shop, purpose: "billing", address:)
    browser = preview_browser(other_session)
    browser.get preview_path + "/new"

    assert_equal 404, browser.response.status
    assert_not_includes browser.response.body, address
  end

  test "preview_ui_rejects_malformed_issuer_identity" do
    issuer = BillingIssuer.create!(shop: @shop, legal_reference: SecureRandom.uuid,
      legal_identity: { "name" => "Synthetic issuer", "vat_number" => 123 })
    BillingIssuerShop.find_by!(shop: @shop).update!(billing_issuer_id: issuer.id)
    before = issuance_state
    browser = preview_browser(@seller_session)
    browser.get preview_path + "/new"

    assert_equal 422, browser.response.status
    assert_includes browser.response.body, I18n.t("billing_invoice_preview.errors.unavailable")
    assert_equal before, issuance_state
    assert_equal 1, issuer.reload.next_number
  end

  test "preview_ui_refuses_a_contested_proof_and_a_stale_version" do
    browser = preview_browser(@seller_session)
    input = preview_parameters
    generate(@preview_draft)
    before = issuance_state
    browser.post preview_path, params: input
    assert_equal 422, browser.response.status
    assert_includes browser.response.body, I18n.t("billing_invoice_preview.errors.stale_version")
    assert_equal before, issuance_state

    BillingB2bDeliveryProofWorkflow.contest!(note: @note, reason: "return", request_key: SecureRandom.uuid)
    before = issuance_state
    browser.get preview_path + "/new"
    assert_equal 422, browser.response.status
    assert_includes browser.response.body, I18n.t("billing_invoice_preview.errors.delivery_proof_unverified")
    assert_equal before, issuance_state
  end

  private
    def preview_path
      "/seller/invoice_drafts/#{@preview_draft.id}/billing_preview"
    end

    def preview_browser(user_session)
      browser = ActionDispatch::Integration::Session.new(Rails.application)
      cookie_jar = ActionDispatch::TestRequest.create.cookie_jar
      cookie_jar.signed[:session_id] = user_session.id
      browser.cookies["session_id"] = cookie_jar[:session_id]
      browser
    end

    def preview_parameters
      values = @legal_details.fetch(:fresh_produce).deep_dup.except(:late_approval)
      { billing_invoice_preview: { version_id: @preview_version.id, fresh_produce: values }, shop_context_version: 1 }
    end
end
