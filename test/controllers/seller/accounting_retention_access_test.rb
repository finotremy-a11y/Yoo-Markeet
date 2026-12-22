require "test_helper"
require "pdf/reader"
require_relative "../../test_helpers/professional_scenario_helper"
require_relative "../../test_helpers/billing_legal_test_helper"

class Seller::AccountingRetentionAccessTest < ActionDispatch::IntegrationTest
  include ProfessionalScenarioHelper
  include BillingLegalTestHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  def users(name)
    { one: @seed_seller, two: @seed_buyer }.fetch(name)
  end

  setup do
    @previous_billing_flag = Rails.configuration.x.billing_enabled
    skip "Requires a disposable isolated test database" unless ENV["BILLING_ISOLATED_TEST"] == "1"

    Rails.configuration.x.billing_enabled = true
    @seed_seller = User.create!(email_address: "owner-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    @seed_buyer = User.create!(email_address: "buyer-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    build_professional_scenario
    @buyer_one = @buyer
    @buyer_two = User.create!(email_address: "buyer-two-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    @buyer_two_session = @buyer_two.sessions.create!

    ActsAsTenant.with_tenant(@shop) do
      @access.update!(can_view_invoice_drafts: true, can_view_deliveries: true)
      @customer.professional_customer_accesses.create!(shop: @shop, user: @buyer_two,
        can_order: true, can_view_invoice_drafts: true, can_view_deliveries: true)
      @product.update!(tax_rate_percent: 20, tax_treatment: "taxable")
      @product.price_rules.find_by!(customer_type: "professional").update!(superseded_at: Time.current)
      @product.price_rules.create!(shop: @shop, created_by: @seller, customer_type: "professional",
        price_cents: 120, price_basis: "ttc", gross_unit_ht_cents: 100)
      @slot.fulfillment_point.update!(fee_cents: 0)

      @note_one = deliver_new_order
      @cart.cart_items.create!(product: @product, quantity: 1)
      @note_two = deliver_new_order
      @cart.cart_items.create!(product: @product, quantity: 1)
      @unbilled_note = deliver_new_order
      @buyer = @buyer_two
      @buyer_session = @buyer_two_session
      @other_product_name = "Synthetic-#{SecureRandom.hex(12)}"
      @product.update!(name: @other_product_name)
      @cart = Cart.create!(user: @buyer_two)
      @cart.cart_items.create!(product: @product, quantity: 1)
      @note_three = deliver_new_order
      @cart.cart_items.create!(product: @product, quantity: 1)
      @note_four = deliver_new_order

      Current.session = @seller_session
      issuer = BillingIssuer.create!(shop: @shop, legal_reference: SecureRandom.uuid, legal_identity: { "name" => "Synthetic issuer" })
      BillingIssuerShop.create!(shop: @shop, billing_issuer: issuer)
      @draft_one, @version_one, @invoice_one = prepare_and_issue([ @note_one ])
      @draft_mixed, @version_mixed, @invoice_mixed = prepare_and_issue([ @note_two, @note_three ])
      @draft_two, @version_two, @invoice_two = prepare_and_issue([ @note_four ])
      @credit_two = issue_credit(@invoice_two)
      @credit_mixed = issue_credit(@invoice_mixed)
    end
    Current.reset
  end

  teardown do
    Rails.configuration.x.billing_enabled = @previous_billing_flag
    Current.reset
  end

  test "disabled billing keeps existing buyer access without the attribution table" do
    Rails.configuration.x.billing_enabled = false
    query = ActsAsTenant.with_tenant(@shop) { DeliveryNote.purchased_by(@buyer_one).to_sql }
    assert_not_includes query, "delivery_note_buyer_attributions"
    sign_in_as(@buyer_one)
    get delivery_note_path(@note_one)
    assert_response :success
    get delivery_note_path(@note_three)
    assert_response :not_found
    get invoice_draft_path(@draft_one)
    assert_response :success
    get billing_credit_path(@credit_two)
    assert_response :not_found
  end

  test "credit access is isolated between shops" do
    first_buyer = @buyer_one
    first_credit = @credit_two
    @seed_seller = User.create!(email_address: "other-owner-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    @seed_buyer = User.create!(email_address: "other-buyer-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    build_professional_scenario
    second_buyer = @buyer
    other_credit = ActsAsTenant.with_tenant(@shop) do
      @access.update!(can_view_invoice_drafts: true, can_view_deliveries: true)
      @product.update!(tax_rate_percent: 20, tax_treatment: "taxable")
      @product.price_rules.find_by!(customer_type: "professional").update!(superseded_at: Time.current)
      @product.price_rules.create!(shop: @shop, created_by: @seller, customer_type: "professional",
        price_cents: 120, price_basis: "ttc", gross_unit_ht_cents: 100)
      @slot.fulfillment_point.update!(fee_cents: 0)
      note = deliver_new_order
      Current.session = @seller_session
      issuer = BillingIssuer.create!(shop: @shop, legal_reference: SecureRandom.uuid, legal_identity: { "name" => "Other issuer" })
      BillingIssuerShop.create!(shop: @shop, billing_issuer: issuer)
      _draft, _version, invoice = prepare_and_issue([ note ])
      issue_credit(invoice)
    end
    Current.reset
    sign_in_as(first_buyer)
    get billing_credit_path(other_credit)
    assert_response :not_found
    sign_in_as(second_buyer)
    get billing_credit_path(other_credit)
    assert_response :success
    get billing_credit_path(first_credit)
    assert_response :not_found
  end

  test "credit reading respects seller and collaborator permissions" do
    sign_in_as(@seller)
    get billing_credit_path(@credit_mixed)
    assert_response :success

    staff = User.create!(email_address: "staff-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    membership = ActsAsTenant.with_tenant(@shop) do
      created = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      %w[professional_customers invoice_drafts deliveries].each do |permission|
        created.permissions.create!(permission: permission, granted_by: @seller, granted_at: Time.current)
      end
      created
    end
    sign_in_as(staff)
    get billing_credit_path(@credit_two)
    assert_response :success
    ActsAsTenant.with_tenant(@shop) { membership.permissions.where(permission: "deliveries").delete_all }
    get billing_credit_path(@credit_two)
    assert_response :not_found
  end

  test "individual rights and closure status survive simulated anonymization" do
    sign_in_as(@seller)
    invoice_params = { billing_invoice: { version_id: @version_one.id, request_key: @invoice_one.request_key,
      legal_details: synthetic_billing_details(customer: @customer, notes: [ @note_one ]) } }
    post seller_invoice_draft_billing_invoices_path(@draft_one), params: invoice_params, as: :json
    assert_response :success
    assert_equal "missing_period", response.parsed_body.fetch("accounting_period_status")
    ActsAsTenant.with_tenant(@shop) do
      BillingAccountingPeriod.create!(shop: @shop, billing_issuer_id: @invoice_one.billing_issuer_id,
        starts_on: @invoice_one.issued_on.beginning_of_year)
    end
    post seller_invoice_draft_billing_invoices_path(@draft_one), params: invoice_params, as: :json
    assert_response :success
    assert_equal "unknown_closure", response.parsed_body.fetch("accounting_period_status")
    line = ActsAsTenant.with_tenant(@shop) { @invoice_one.billing_invoice_lines.first }
    post seller_billing_invoice_credits_path(@invoice_one), params: {
      billing_credit: { request_key: SecureRandom.uuid, lines: [ { original_line_id: line.id, quantity: "1" } ],
        expected: { base_cents: 100, tax_cents: 20, total_cents: 120 },
        identity_confirmation: synthetic_identity_confirmation(@invoice_one), credit_intention: "original_invoice" }
    }, as: :json
    assert_response :success
    assert_equal "unknown_closure", response.parsed_body.fetch("accounting_period_status")
    @credit_one = ActsAsTenant.with_tenant(@shop) { BillingDocument.find(response.parsed_body.fetch("id")) }

    sign_in_as(@buyer_one)
    get invoice_draft_path(@draft_one)
    assert_response :success
    assert_includes response.body, billing_credit_path(@credit_one)
    get billing_credit_path(@credit_one)
    assert_response :success
    assert_includes response.body, "Pommes"
    assert_not_includes response.body, @other_product_name
    assert_equal "no-store", response.headers["Cache-Control"]
    get billing_credit_path(@credit_two)
    assert_response :not_found
    get billing_credit_path(@credit_mixed)
    assert_response :not_found
    assert_not_includes response.body, @other_product_name
    get invoice_draft_path(@draft_mixed)
    assert_response :not_found
    get delivery_note_path(@note_three)
    assert_response :not_found
    sign_in_as(@buyer_two)
    get delivery_note_path(@note_three)
    assert_response :success
    get billing_credit_path(@credit_two)
    assert_response :success
    get billing_credit_path(@credit_one)
    assert_response :not_found
    get billing_credit_path(@credit_mixed)
    assert_response :not_found
    get delivery_note_path(@note_one)
    assert_response :not_found

    ActsAsTenant.with_tenant(@shop) do
      assert_raises(ActiveRecord::StatementInvalid) do
        DeliveryNoteBuyerAttribution.transaction(requires_new: true) do
          DeliveryNoteBuyerAttribution.create!(shop: @shop, delivery_note: @note_one, user: @buyer_two)
        end
      end
      assert_raises(ActiveRecord::InvalidForeignKey) do
        DeliveryNoteBuyerAttribution.transaction(requires_new: true) do
          DeliveryNoteBuyerAttribution.create!(shop: @shop, delivery_note: @unbilled_note, user: @buyer_one)
        end
      end
      [ [ @note_one, @buyer_one ], [ @note_two, @buyer_one ], [ @note_three, @buyer_two ], [ @note_four, @buyer_two ] ].each do |note, buyer|
        DeliveryNoteBuyerAttribution.create!(shop: @shop, delivery_note: note, user: buyer)
      end
      if ENV["BILLING_ISOLATED_TEST"] == "1"
        assert_raises(ActiveRecord::StatementInvalid) do
          DeliveryNoteBuyerAttribution.transaction(requires_new: true) do
            DeliveryNoteBuyerAttribution.find_by!(delivery_note: @note_one).delete
          end
        end
      end
      Order.where(id: [ @note_one.order_id, @note_two.order_id, @note_three.order_id, @note_four.order_id ]).update_all(
        user_id: nil, fulfillment_slot_id: nil, submission_key: nil, summary_digest: nil, anonymized_at: Time.current
      )
    end

    sign_in_as(@buyer_one)
    get invoice_draft_path(@draft_one)
    assert_response :success
    get billing_credit_path(@credit_one)
    assert_response :success
    get billing_credit_path(@credit_mixed)
    assert_response :not_found
    get invoice_draft_version_path(@draft_one, @version_one, format: :pdf)
    assert_response :success
    assert_includes PDF::Reader.new(StringIO.new(response.body)).pages.map(&:text).join, "Pommes"
    get delivery_note_path(@note_one, format: :pdf)
    assert_response :success
    get delivery_note_path(@unbilled_note)
    assert_response :success
    get delivery_note_path(@note_three)
    assert_response :not_found
    get invoice_draft_path(@draft_mixed)
    assert_response :not_found
    get invoice_draft_version_path(@draft_mixed, @version_mixed, format: :pdf)
    assert_response :not_found
    ActsAsTenant.with_tenant(@shop) do
      assert BillingDocumentPolicy::Scope.new(@buyer_one, BillingDocument).resolve.exists?(id: @invoice_one.id)
      assert_not BillingDocumentPolicy::Scope.new(@buyer_one, BillingDocument).resolve.exists?(id: @invoice_mixed.id)
      @access.update!(can_view_deliveries: false)
    end
    get invoice_draft_path(@draft_one)
    assert_response :success
    assert_includes response.body, I18n.t("invoicing.masked_sources")
    assert_not_includes response.body, "Pommes"
    assert_not_includes response.body, billing_credit_path(@credit_one)
    get billing_credit_path(@credit_one)
    assert_response :not_found
    get invoice_draft_version_path(@draft_one, @version_one, format: :pdf)
    assert_response :success
    text = PDF::Reader.new(StringIO.new(response.body)).pages.map(&:text).join
    assert_not_includes text, "Pommes"
    assert_includes text, I18n.t("invoicing.masked_sources")
    get delivery_note_path(@note_one)
    assert_response :not_found
    ActsAsTenant.with_tenant(@shop) { @access.update!(revoked_at: Time.current) }
    get invoice_draft_path(@draft_one)
    assert_response :not_found

    sign_in_as(@buyer_two)
    get billing_credit_path(@credit_two)
    assert_response :success
    get billing_credit_path(@credit_one)
    assert_response :not_found
    get billing_credit_path(@credit_mixed)
    assert_response :not_found
    get delivery_note_path(@note_three, format: :pdf)
    assert_response :success
    get delivery_note_path(@unbilled_note)
    assert_response :not_found
    get delivery_note_path(@note_one)
    assert_response :not_found
    get invoice_draft_path(@draft_one)
    assert_response :not_found
    get invoice_draft_path(@draft_mixed)
    assert_response :not_found
  end

  private
    def deliver_new_order
      order = submit_professional_order
      deliver_professional_order(order)
      order.reload.delivery_note
    end

    def prepare_and_issue(notes)
      month = notes.first.delivered_at.in_time_zone("Paris").strftime("%Y-%m")
      draft = InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id,
        month:, note_ids: notes.map(&:id), key: SecureRandom.uuid)
      version = InvoiceDraftWorkflow.generate!(actor: @seller, draft_id: draft.id, key: SecureRandom.uuid)
      issuer_name = BillingIssuer.find_by!(id: BillingIssuerShop.find_by!(shop: @shop).billing_issuer_id).legal_identity.fetch("name")
      details = synthetic_billing_details(customer: @customer, notes:, issuer_name:)
      document = BillingWorkflow.issue!(actor: @seller, draft_id: draft.id, version_id: version.id,
        request_key: SecureRandom.uuid, legal_details: details)
      [ draft, version, document ]
    end

    def issue_credit(invoice)
      line = invoice.billing_invoice_lines.order(:id).first
      BillingWorkflow.credit!(actor: @seller, invoice_id: invoice.id,
        lines: [ { original_line_id: line.id, quantity: "1" } ], expected: { base_cents: 100, tax_cents: 20, total_cents: 120 },
        request_key: SecureRandom.uuid, identity_confirmation: synthetic_identity_confirmation(invoice),
        credit_intention: "original_invoice")
    end
end
