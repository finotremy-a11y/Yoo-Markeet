require "test_helper"
require_relative "../../test_helpers/professional_scenario_helper"
require_relative "../../test_helpers/billing_legal_test_helper"

class Seller::BillingDocumentsControllerTest < ActionDispatch::IntegrationTest
  include ProfessionalScenarioHelper
  include BillingLegalTestHelper
  self.fixture_table_names = []

  uses_transaction :test_a_seller_can_explicitly_credit_part_of_a_frozen_fee,
    :test_a_zero_rate_fee_requires_an_explicit_qualified_and_traceable_choice,
    :test_an_issued_BL_remains_excluded_after_abandonment_and_a_full_line_credit

  def users(name)
    { one: @seed_seller, two: @seed_buyer }.fetch(name)
  end

  setup do
    @previous_billing_flag = Rails.configuration.x.billing_enabled
    @previous_original_issuance_flag = ENV["BILLING_DEFINITIVE_ORIGINAL_ISSUANCE_TEST"]
    @previous_original_renderer_flag = ENV["BILLING_DEFINITIVE_ORIGINAL_TEST"]
    skip "Requires a disposable isolated test database" if self.class.uses_transaction?(name) && ENV["BILLING_ISOLATED_TEST"] != "1"

    if ENV["BILLING_ISOLATED_TEST"] == "1"
      ENV["BILLING_DEFINITIVE_ORIGINAL_ISSUANCE_TEST"] = "1"
      ENV["BILLING_DEFINITIVE_ORIGINAL_TEST"] = "1"
    end
    Rails.configuration.x.billing_enabled = false
    @seed_seller = User.create!(email_address: "billing-seller-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    @seed_buyer = User.create!(email_address: "billing-buyer-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    build_professional_scenario
    Current.reset
  end

  teardown do
    Rails.configuration.x.billing_enabled = @previous_billing_flag
    ENV["BILLING_DEFINITIVE_ORIGINAL_ISSUANCE_TEST"] = @previous_original_issuance_flag
    ENV["BILLING_DEFINITIVE_ORIGINAL_TEST"] = @previous_original_renderer_flag
    Current.reset
  end

  test "billing routes remain unavailable when the feature is disabled" do
    sign_in_as(@seller)

    post seller_invoice_draft_billing_invoices_path(1), params: {
      billing_invoice: { version_id: 1, request_key: "disabled" }
    }
    assert_response :not_found

    post seller_billing_invoice_credits_path(1), params: {
      billing_credit: { request_key: "disabled", lines: [], expected: {} }
    }
    assert_response :not_found
  end

  test "a collaborator with source access can read but cannot issue" do
    Rails.configuration.x.billing_enabled = true
    draft, version = ActsAsTenant.with_tenant(@shop) do
      order = submit_professional_order
      deliver_professional_order(order)
      note = order.reload.delivery_note
      month = note.delivered_at.in_time_zone("Paris").strftime("%Y-%m")
      Current.session = @seller_session
      draft = InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id,
        month: month, note_ids: [ note.id ], key: "billing-permission")
      version = InvoiceDraftWorkflow.generate!(actor: @seller, draft_id: draft.id, key: "billing-permission")
      [ draft, version ]
    end

    staff = User.create!(email_address: "billing-staff@example.test", password: "password", email_verified_at: Time.current)
    ActsAsTenant.with_tenant(@shop) do
      membership = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      %w[professional_customers invoice_drafts deliveries].each do |permission|
        membership.permissions.create!(permission: permission, granted_by: @seller, granted_at: Time.current)
      end
    end
    before_count = ActsAsTenant.with_tenant(@shop) { BillingDocument.count }
    sign_in_as(staff)
    get invoice_draft_path(draft)
    assert_response :success
    get invoice_draft_version_path(draft, version, format: :pdf)
    assert_response :success
    post seller_invoice_draft_billing_invoices_path(draft), params: {
      billing_invoice: { version_id: version.id, request_key: SecureRandom.uuid }
    }

    assert_response ENV["BILLING_ISOLATED_TEST"] == "1" ? :forbidden : :not_found
    assert_equal before_count, ActsAsTenant.with_tenant(@shop) { BillingDocument.count }

    ActsAsTenant.with_tenant(@shop) { @access.update!(can_view_invoice_drafts: true) }
    sign_in_as(@buyer)
    get invoice_draft_path(draft)
    assert_response :success
    get invoice_draft_version_path(draft, version, format: :pdf)
    assert_response :success
  end

  test "a seller can explicitly credit part of a frozen fee" do
    Rails.configuration.x.billing_enabled = true
    draft, version, note = ActsAsTenant.with_tenant(@shop) do
      @product.update!(tax_rate_percent: 20, tax_treatment: "taxable")
      @product.price_rules.find_by!(customer_type: "professional").update!(superseded_at: Time.current)
      @product.price_rules.create!(shop: @shop, created_by: @seller, customer_type: "professional",
        price_cents: 120, price_basis: "ttc", gross_unit_ht_cents: 100)
      @slot.fulfillment_point.update!(fee_cents: 120, fee_price_basis: "ttc")
      order = submit_professional_order
      deliver_professional_order(order)
      note = order.reload.delivery_note
      Current.session = @seller_session
      draft = InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id,
        month: note.delivered_at.in_time_zone("Paris").strftime("%Y-%m"), note_ids: [ note.id ], key: SecureRandom.uuid)
      version = InvoiceDraftWorkflow.generate!(actor: @seller, draft_id: draft.id, key: SecureRandom.uuid)
      issuer = BillingIssuer.create!(shop: @shop, legal_reference: SecureRandom.uuid, legal_identity: { "name" => "Synthetic issuer" })
      BillingIssuerShop.create!(shop: @shop, billing_issuer: issuer)
      [ draft, version, note ]
    end
    frozen_note = note.snapshot.deep_dup
    sign_in_as(@seller)
    post seller_invoice_draft_billing_invoices_path(draft), params: {
      billing_invoice: { version_id: version.id, request_key: SecureRandom.uuid }
    }, as: :json
    assert_response :bad_request
    assert_equal 1, ActsAsTenant.with_tenant(@shop) { BillingIssuer.first.next_number }
    details = synthetic_billing_details(customer: @customer, notes: [ note ])
    other_address = ActsAsTenant.with_tenant(@shop) do
      other = ProfessionalCustomer.create!(name: "Other synthetic customer")
      other.professional_addresses.create!(shop: @shop, purpose: "billing", address: "Other address")
    end
    foreign_details = details.deep_dup
    foreign_details[:customer][:billing_address_id] = other_address.id
    post seller_invoice_draft_billing_invoices_path(draft), params: {
      billing_invoice: { version_id: version.id, request_key: SecureRandom.uuid, legal_details: foreign_details }
    }, as: :json
    assert_response :unprocessable_entity
    assert_equal 1, ActsAsTenant.with_tenant(@shop) { BillingIssuer.first.next_number }
    injected_details = details.deep_dup
    injected_details[:customer][:shop_id] = @shop.id
    post seller_invoice_draft_billing_invoices_path(draft), params: {
      billing_invoice: { version_id: version.id, request_key: SecureRandom.uuid, legal_details: injected_details }
    }, as: :json
    assert_response :bad_request
    assert_equal 1, ActsAsTenant.with_tenant(@shop) { BillingIssuer.first.next_number }
    unqualified_details = details.deep_dup
    unqualified_details[:declarations][:transaction] = "unknown"
    post seller_invoice_draft_billing_invoices_path(draft), params: {
      billing_invoice: { version_id: version.id, request_key: SecureRandom.uuid, legal_details: unqualified_details }
    }, as: :json
    assert_response :unprocessable_entity
    injected_declarations = details.deep_dup
    injected_declarations[:declarations][:shop_id] = @shop.id
    post seller_invoice_draft_billing_invoices_path(draft), params: {
      billing_invoice: { version_id: version.id, request_key: SecureRandom.uuid, legal_details: injected_declarations }
    }, as: :json
    assert_response :bad_request
    assert_equal 1, ActsAsTenant.with_tenant(@shop) { BillingIssuer.first.next_number }
    details[:declarations][:customer_vat_number] = "FR123"
    post seller_invoice_draft_billing_invoices_path(draft), params: {
      billing_invoice: { version_id: version.id, request_key: SecureRandom.uuid, legal_details: details }
    }, as: :json
    assert_response :success
    invoice_id = response.parsed_body.fetch("id")
    invoice = ActsAsTenant.with_tenant(@shop) { BillingDocument.find(invoice_id) }
    assert_equal "FR123", invoice.legal_snapshot.dig("declarations", "customer_vat_number")
    assert_equal({ "status" => "not_gaec" }, invoice.legal_snapshot.dig("declarations", "gaec"))
    fee = ActsAsTenant.with_tenant(@shop) { BillingInvoiceFee.find_by!(billing_document_id: invoice_id) }
    changed = synthetic_identity_confirmation(invoice)
    changed[:customer][:siren] = "111111111"
    post seller_billing_invoice_credits_path(invoice_id), params: {
      billing_credit: { request_key: SecureRandom.uuid, lines: [], fees: [ { original_fee_id: fee.id, commercial_cents: 60 } ],
        expected: { base_cents: 50, tax_cents: 10, total_cents: 60 }, identity_confirmation: changed, credit_intention: "original_invoice" }
    }, as: :json
    assert_response :unprocessable_entity
    assert_equal 2, ActsAsTenant.with_tenant(@shop) { BillingIssuer.first.next_number }
    key = SecureRandom.uuid
    credit_input = { request_key: key, lines: [], fees: [ { original_fee_id: fee.id, commercial_cents: 60 } ],
      expected: { base_cents: 50, tax_cents: 10, total_cents: 60 }, identity_confirmation: synthetic_identity_confirmation(invoice) }
    post seller_billing_invoice_credits_path(invoice_id), params: { billing_credit: credit_input }, as: :json
    assert_response :unprocessable_entity
    assert_equal 2, ActsAsTenant.with_tenant(@shop) { BillingIssuer.first.next_number }
    post seller_billing_invoice_credits_path(invoice_id), params: {
      billing_credit: credit_input.merge(credit_intention: "original_invoice")
    }, as: :json
    assert_response :success
    credit_id = response.parsed_body.fetch("id")
    assert_equal 60, ActsAsTenant.with_tenant(@shop) { BillingCreditFee.find_by!(billing_document_id: credit_id).commercial_cents }
    post seller_billing_invoice_credits_path(invoice_id), params: {
      billing_credit: credit_input.merge(credit_intention: "refund")
    }, as: :json
    assert_response :unprocessable_entity
    get billing_credit_path(credit_id)
    assert_response :success
    assert_includes response.body, I18n.t("orders.fee")
    assert_equal frozen_note, note.reload.snapshot
  end

  test "a zero rate fee requires an explicit qualified and traceable choice" do
    Rails.configuration.x.billing_enabled = true
    draft, version, note = ActsAsTenant.with_tenant(@shop) do
      @product.update!(tax_rate_percent: 0, tax_treatment: "exempt", tax_legal_reference: "SYNTHETIC")
      @product.price_rules.find_by!(customer_type: "professional").update!(superseded_at: Time.current)
      @product.price_rules.create!(shop: @shop, created_by: @seller, customer_type: "professional",
        price_cents: 100, price_basis: "ht", gross_unit_ht_cents: 100)
      @slot.fulfillment_point.update!(fee_cents: 0, fee_price_basis: "ht")
      order = submit_professional_order
      # Model a synthetic historical order before its delivery note is captured.
      summary = order.summary.deep_dup
      summary["fee_cents"] = 10
      summary["total_cents"] += 10
      Order.where(id: order.id).update_all(fee_cents: 10, total_cents: order.total_cents + 10, summary:)
      order.reload
      deliver_professional_order(order)
      note = order.reload.delivery_note
      Current.session = @seller_session
      draft = InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id,
        month: note.delivered_at.in_time_zone("Paris").strftime("%Y-%m"), note_ids: [ note.id ], key: SecureRandom.uuid)
      version = InvoiceDraftWorkflow.generate!(actor: @seller, draft_id: draft.id, key: SecureRandom.uuid)
      issuer = BillingIssuer.create!(shop: @shop, legal_reference: SecureRandom.uuid, legal_identity: { "name" => "Synthetic issuer" })
      BillingIssuerShop.create!(shop: @shop, billing_issuer: issuer)
      [ draft, version, note ]
    end
    sign_in_as(@seller)
    key = SecureRandom.uuid
    input = { version_id: version.id, request_key: key, legal_details: synthetic_billing_details(customer: @customer, notes: [ note ]) }
    post seller_invoice_draft_billing_invoices_path(draft), params: { billing_invoice: input }, as: :json
    assert_response :unprocessable_entity
    choice = { delivery_note_id: note.id, tax_rate_percent: "0", tax_treatment: "exempt",
      tax_legal_reference: "SYNTHETIC", evidence_reference: "Synthetic evidence" }
    post seller_invoice_draft_billing_invoices_path(draft), params: {
      billing_invoice: input.merge(fee_qualifications: [ choice ])
    }, as: :json
    assert_response :success
    fee = ActsAsTenant.with_tenant(@shop) { BillingInvoiceFee.find_by!(billing_document_id: response.parsed_body.fetch("id")) }
    assert_equal [ "explicit", "Synthetic evidence" ], fee.data.values_at("qualification_origin", "evidence_reference")
  end

  test "an issued BL remains excluded after abandonment and a full line credit" do
    Rails.configuration.x.billing_enabled = true
    notes, draft, version = ActsAsTenant.with_tenant(@shop) do
      @product.update!(tax_rate_percent: 20, tax_treatment: "taxable")
      @product.price_rules.find_by!(customer_type: "professional").update!(superseded_at: Time.current)
      @product.price_rules.create!(shop: @shop, created_by: @seller, customer_type: "professional",
        price_cents: 120, price_basis: "ttc", gross_unit_ht_cents: 100)
      @slot.fulfillment_point.update!(fee_cents: 0)
      first = submit_professional_order
      deliver_professional_order(first)
      @cart.cart_items.create!(product: @product, quantity: 1)
      second = submit_professional_order
      deliver_professional_order(second)
      notes = [ first.reload.delivery_note, second.reload.delivery_note ]
      Current.session = @seller_session
      month = notes.first.delivered_at.in_time_zone("Paris").strftime("%Y-%m")
      draft = InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id,
        month: month, note_ids: [ notes.first.id ], key: "billing-source")
      version = InvoiceDraftWorkflow.generate!(actor: @seller, draft_id: draft.id, key: "billing-source")
      issuer = BillingIssuer.create!(shop: @shop, legal_reference: SecureRandom.uuid, legal_identity: { "name" => "Synthetic issuer" })
      BillingIssuerShop.create!(shop: @shop, billing_issuer: issuer)
      [ notes, draft, version ]
    end
    sign_in_as(@seller)
    post seller_invoice_draft_billing_invoices_path(draft), params: {
      billing_invoice: { version_id: version.id, request_key: SecureRandom.uuid,
        legal_details: synthetic_billing_details(customer: @customer, notes: [ notes.first ]) }
    }
    assert_response :success
    invoice_id = response.parsed_body.fetch("id")
    invoice = ActsAsTenant.with_tenant(@shop) { BillingDocument.find(invoice_id) }
    post seller_invoice_draft_abandonment_path(draft)
    assert_redirected_to invoice_draft_path(draft)

    line = ActsAsTenant.with_tenant(@shop) { BillingInvoiceLine.find_by!(billing_document_id: invoice_id) }
    credit_params = {
      billing_credit: {
        request_key: SecureRandom.uuid, lines: [ { original_line_id: line.id, quantity: "2" } ],
        expected: { base_cents: 200, tax_cents: 40, total_cents: 240 },
        identity_confirmation: synthetic_identity_confirmation(invoice), credit_intention: "original_invoice"
      }
    }
    staff = User.create!(email_address: "billing-credit-staff@example.test", password: "password", email_verified_at: Time.current)
    ActsAsTenant.with_tenant(@shop) do
      membership = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      %w[professional_customers invoice_drafts deliveries].each do |permission|
        membership.permissions.create!(permission: permission, granted_by: @seller, granted_at: Time.current)
      end
    end
    sign_in_as(staff)
    post seller_billing_invoice_credits_path(invoice_id), params: credit_params
    assert_response :forbidden

    other = User.create!(email_address: "billing-other@example.test", password: "password", email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: other, status: "accepted")
    Shop.create!(user: other, seller_application: application, name: "Synthetic other")
    sign_in_as(other)
    post seller_billing_invoice_credits_path(invoice_id), params: credit_params
    assert_response :not_found

    sign_in_as(@seller)
    post seller_billing_invoice_credits_path(invoice_id), params: credit_params
    assert_response :success

    month = notes.first.delivered_at.in_time_zone("Paris").strftime("%Y-%m")
    get new_seller_professional_customer_invoice_draft_path(@customer), params: { month: month }
    assert_response :success
    assert_select "input[name='invoice_draft[delivery_note_ids][]'][value=?]", notes.first.id.to_s, count: 0
    assert_select "input[name='invoice_draft[delivery_note_ids][]'][value=?]", notes.last.id.to_s, count: 1
    post seller_professional_customer_invoice_drafts_path(@customer), params: {
      invoice_draft: { month: month, delivery_note_ids: notes.map { |note| note.id.to_s }, preparation_key: SecureRandom.uuid }
    }
    assert_redirected_to new_seller_professional_customer_invoice_draft_path(@customer)
    assert_equal I18n.t("invoicing.invalid_selection"), flash[:alert]

    post seller_professional_customer_invoice_drafts_path(@customer), params: {
      invoice_draft: { month: month, delivery_note_ids: [ notes.last.id.to_s ], preparation_key: SecureRandom.uuid }
    }
    replacement = ActsAsTenant.with_tenant(@shop) { InvoiceDraft.order(:id).last }
    assert_redirected_to invoice_draft_path(replacement)
    ActsAsTenant.with_tenant(@shop) do
      replacement.invoice_draft_deliveries.create!(shop: @shop, delivery_note: notes.first)
    end
    post seller_invoice_draft_versions_path(replacement), params: { generation_key: SecureRandom.uuid }
    replacement_version = ActsAsTenant.with_tenant(@shop) { replacement.invoice_draft_versions.order(:number).last }
    post seller_invoice_draft_billing_invoices_path(replacement), params: {
      billing_invoice: { version_id: replacement_version.id, request_key: SecureRandom.uuid,
        legal_details: synthetic_billing_details(customer: @customer, notes:) }
    }
    assert_response :unprocessable_entity
    assert_equal 2, ActsAsTenant.with_tenant(@shop) { BillingDocument.count }
    assert_raises(ActiveRecord::RecordNotUnique) do
      ActsAsTenant.with_tenant(@shop) do
        BillingDocumentDelivery.transaction(requires_new: true) do
          BillingDocumentDelivery.insert_all!([ { shop_id: @shop.id, billing_document_id: invoice_id, delivery_note_id: notes.first.id } ])
        end
      end
    end
  end
end
