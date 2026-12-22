unless ENV["RAILS_ENV"] == "test" && ENV["BILLING_ISOLATED_TEST"] == "1" &&
    ENV["BILLING_B2C_INVOICE_WORKFLOW_TEST"] == "1"
  raise "B2C invoice tests require the explicit disposable isolated runner"
end
require_relative "../../../config/environment"
require_relative "../../../lib/billing_isolated_schema_guard"
BillingIsolatedSchemaGuard.verify!
require "test_helper"
require "timeout"

class Seller::BillingB2cInvoicesControllerTest < ActionDispatch::IntegrationTest
  self.fixture_table_names = []
  self.use_transactional_tests = false

  setup do
    @previous_billing = Rails.configuration.x.billing_enabled
    Rails.configuration.x.billing_enabled = true
    @seller = synthetic_user(seller: true)
    @buyer = synthetic_user
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Synthetic invoice shop")
    @seller_session = @seller.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 1)
    @buyer_session = @buyer.sessions.create!

    ActsAsTenant.with_tenant(@shop) do
      Current.session = @seller_session
      @product = Product.create!(name: "Synthetic product", unit_code: "piece", minimum_quantity: 1,
        quantity_step: 1, published: true, tax_rate_percent: 20, tax_treatment: "taxable")
      @product.price_rules.create!(shop: @shop, created_by: @seller, price_cents: 120,
        price_basis: "ttc", gross_unit_ht_cents: 100)
      ProductInventory.adjust!(product: @product, quantity: 10, movement_type: "receipt", reason: "Synthetic", actor: @seller)
      point = FulfillmentPoint.create!(name: "Synthetic pickup", mode: "pickup", location: "Synthetic")
      slot = point.fulfillment_slots.create!(shop: @shop, starts_at: 2.days.from_now,
        ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 10)
      @cart = Cart.create!(user: @buyer)
      @cart.cart_items.create!(product: @product, quantity: 2)
      issuer = BillingIssuer.create!(shop: @shop, legal_reference: "SYNTHETIC-#{SecureRandom.uuid}",
        legal_identity: { "name" => "Synthetic issuer", "address" => "Synthetic address" })
      BillingIssuerShop.create!(shop: @shop, billing_issuer: issuer)

      Current.session = @buyer_session
      context = { "customer_kind" => "consumer", "sale_country" => "france", "invoice_request" => "requested",
        "delivery_destination" => "not_applicable" }
      preview = OrderSubmission.prepare!(actor: @buyer, cart_id: @cart.id, slot_id: slot.id, b2c_context: context)
      @order = OrderSubmission.call(actor: @buyer, accepted_token: preview.fetch(:token))
      Current.session = @seller_session
      OrderWorkflow.call(order_id: @order.id, actor: @seller, action: "accept", idempotency_key: SecureRandom.uuid,
        final_fulfillment: @order.summary.slice("point", "slot_id", "slot"), final_fulfillment_at: slot.starts_at.iso8601(6))
      %w[prepare mark_ready].each do |action|
        OrderWorkflow.call(order_id: @order.id, actor: @seller, action:, idempotency_key: SecureRandom.uuid)
      end
      @handover = BillingB2cHandover.record!(actor: @seller, order_id: @order.id, request_key: SecureRandom.uuid,
        items: @order.order_items.map { |item| { order_item_id: item.id, quantity: item.quantity.to_s("F") } })
    end
    sign_in_as(@seller)
    Current.session.update!(selected_shop_id: @shop.id, shop_context_version: 1)
    @http_session = Current.session
  end

  teardown do
    Rails.configuration.x.billing_enabled = @previous_billing
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "follow-up list and explicit assessment remain read only for invoice creation" do
    get seller_b2c_followups_path
    assert_response :success
    assert_includes response.body, I18n.t("invoicing.b2c_followup.not_evaluated")
    get seller_order_path(@order)
    assert_response :success
    assert_includes response.body, I18n.t("invoicing.b2c_followup.submit")
    key = SecureRandom.uuid
    attributes = { shop_context_version: 1, billing_b2c_followup: {
      request_key: key, handover_event_id: @handover.id, pickup_invoice_requested: "1"
    } }
    2.times do
      post seller_order_b2c_followup_path(@order), params: attributes
      assert_redirected_to seller_b2c_followups_path
      assert_equal I18n.t("invoicing.b2c_followup.evaluated"), flash[:notice]
    end
    ActsAsTenant.with_tenant(@shop) do
      assert_equal 1, BillingB2cFollowupEvaluation.where(order_id: @order.id).count
      assert_empty BillingDocument.where(b2c_order_id: @order.id)
    end
    get seller_b2c_followups_path
    assert_includes response.body, I18n.t("invoicing.b2c_followup.results.eligible")
  end

  test "follow-up index and assessment refuse another shop" do
    other = synthetic_user(seller: true)
    application = SellerApplication.create!(user: other, status: "accepted")
    shop = Shop.create!(user: other, seller_application: application, name: "Other synthetic shop")
    sign_in_as(other)
    Current.session.update!(selected_shop_id: shop.id, shop_context_version: 1)
    get seller_b2c_followups_path
    assert_response :success
    assert_not_includes response.body, I18n.t("orders.number", number: @order.id)
    post seller_order_b2c_followup_path(@order), params: { shop_context_version: 1,
      billing_b2c_followup: { request_key: SecureRandom.uuid, handover_event_id: @handover.id,
        pickup_invoice_requested: "1" } }
    assert_response :not_found
  end

  test "blocked home delivery evaluation persists without issuing or consuming a number" do
    order = delivery_order(customer_kind: "unknown")
    item = ActsAsTenant.with_tenant(@shop) { order.order_items.sole }
    issuer = ActsAsTenant.with_tenant(@shop) { BillingIssuer.first }
    number = issuer.next_number
    post seller_order_b2c_handover_path(order), params: {
      shop_context_version: 1, billing_b2c_handover: { request_key: SecureRandom.uuid, attested: "1",
        items: [ { order_item_id: item.id, quantity: item.quantity.to_s("F") } ] }
    }
    assert_redirected_to seller_order_path(order)
    assert_equal I18n.t("invoicing.b2c_handover.invoice_pending"), flash[:alert]
    ActsAsTenant.with_tenant(@shop) do
      evaluation = BillingB2cFollowupEvaluation.find_by!(order_id: order.id)
      assert_equal "blocked", evaluation.result
      assert_empty BillingDocument.where(b2c_order_id: order.id)
      assert_equal number, issuer.reload.next_number
    end
  end

  test "owner issues and downloads a marked test invoice even after withdrawal of the handover" do
    get seller_order_path(@order)
    assert_response :success
    assert_includes response.body, I18n.t("invoicing.b2c_invoice.pickup_requested")
    statements = []
    subscriber = ->(_name, _start, _finish, _id, payload) { statements << payload[:sql] }
    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      post seller_order_b2c_invoice_path(@order), params: invoice_params
    end

    assert_redirected_to seller_order_path(@order)
    assert_equal I18n.t("invoicing.b2c_invoice.created"), flash[:notice]
    assert_empty statements.grep(/payment_status|order_payment_records|SELECT\s+"orders"\.\*/i)
    get seller_order_b2c_invoice_path(@order)
    assert_response :success
    assert_includes response.headers["Content-Disposition"], "facture-TEST"
    assert_includes response.headers["Cache-Control"], "no-store"
    bytes = response.body
    assert_includes PDF::Reader.new(StringIO.new(bytes)).pages.first.text, BillingB2cInvoicePdf.marker

    ActsAsTenant.with_tenant(@shop) do
      Current.set(session: @http_session) do
        BillingB2cHandover.invalidate!(actor: @seller, order_id: @order.id,
          request_key: SecureRandom.uuid, original_event_id: @handover.id)
      end
    end
    get seller_order_b2c_invoice_path(@order)
    assert_response :success
    assert_equal bytes, response.body
  end

  test "partial credit form is hidden and a direct request is refused" do
    post seller_order_b2c_invoice_path(@order), params: invoice_params
    assert_equal I18n.t("invoicing.b2c_invoice.created"), flash[:notice]
    item_id = ActsAsTenant.with_tenant(@shop) { @order.order_items.sole.id }
    event = ActsAsTenant.with_tenant(@shop) do
      Current.set(session: @http_session) do
        withdrawal = BillingB2cHandover.invalidate!(actor: @seller, order_id: @order.id,
          request_key: SecureRandom.uuid, original_event_id: @handover.id)
        BillingB2cHandover.amend!(actor: @seller, order_id: @order.id, request_key: SecureRandom.uuid,
          original_event_id: withdrawal.id, reason: "goods_returned",
          items: [ { order_item_id: item_id, quantity: "1" } ])
      end
    end
    get seller_order_path(@order)
    assert_response :success
    assert_not_includes response.body, I18n.t("invoicing.b2c_credit.partial_submit")
    assert_includes response.body, I18n.t("invoicing.b2c_credit.total_goods")

    post seller_order_b2c_credit_path(@order), params: {
      shop_context_version: 1,
      billing_b2c_credit: { request_key: SecureRandom.uuid, event_id: event.id.to_s, attested: "1",
        lines: [ { order_item_id: item_id.to_s, quantity: "1" } ] }
    }
    assert_redirected_to seller_order_path(@order)
    assert_equal I18n.t("invoicing.b2c_credit.partial_disabled"), flash[:alert]
    ActsAsTenant.with_tenant(@shop) do
      assert_empty BillingDocument.where(kind: "credit")
    end
  end

  test "a different shop cannot issue or download the invoice" do
    other = synthetic_user(seller: true)
    application = SellerApplication.create!(user: other, status: "accepted")
    shop = Shop.create!(user: other, seller_application: application, name: "Other synthetic shop")
    sign_in_as(other)
    Current.session.update!(selected_shop_id: shop.id, shop_context_version: 1)
    post seller_order_b2c_invoice_path(@order), params: invoice_params
    assert_response :not_found
    get seller_order_b2c_invoice_path(@order)
    assert_response :not_found
  end

  test "an invoice that has not been issued is not downloadable" do
    get seller_order_b2c_invoice_path(@order)
    assert_response :not_found
  end

  test "a request recorded at checkout is sufficient for a pickup invoice" do
    post seller_order_b2c_invoice_path(@order), params: {
      shop_context_version: 1,
      billing_b2c_invoice: { request_key: SecureRandom.uuid, pickup_invoice_requested: "0" }
    }

    assert_redirected_to seller_order_path(@order)
    assert_equal I18n.t("invoicing.b2c_invoice.created"), flash[:notice]
    assert_equal 1, ActsAsTenant.with_tenant(@shop) {
      BillingDocument.where(b2c_order_id: @order.id, kind: "invoice").count
    }
  end

  test "a disabled guard blocks the invoice route without blocking the order" do
    ENV[BillingB2cInvoiceWorkflow::FLAG] = "0"
    get seller_order_path(@order)
    assert_response :success
    assert_not_includes response.body, I18n.t("invoicing.b2c_invoice.title")
    post seller_order_b2c_invoice_path(@order), params: invoice_params
    assert_response :not_found
  ensure
    ENV[BillingB2cInvoiceWorkflow::FLAG] = "1"
  end

  test "a home delivery handover issues one invoice with a strict retry and no payment access" do
    order = delivery_order
    item = ActsAsTenant.with_tenant(@shop) { order.order_items.sole }
    key = SecureRandom.uuid
    params = { shop_context_version: 1, billing_b2c_handover: {
      request_key: key, attested: "1", items: [ { order_item_id: item.id, quantity: item.quantity.to_s("F") } ]
    } }
    statements = []
    subscriber = ->(_name, _start, _finish, _id, payload) { statements << payload[:sql] }

    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      2.times do
        post seller_order_b2c_handover_path(order), params: params
        assert_redirected_to seller_order_path(order)
        assert_equal I18n.t("invoicing.b2c_handover.created_with_invoice"), flash[:notice]
      end
    end
    assert_empty statements.grep(/payment_status|order_payment_records|SELECT\s+"orders"\.\*/i)
    ActsAsTenant.with_tenant(@shop) do
      assert_equal 1, BillingB2cHandoverEvent.where(order_id: order.id).count
      assert_equal 1, BillingDocument.where(b2c_order_id: order.id, kind: "invoice").count
    end
  end

  test "a corrected home handover issues one invoice without accessing payment data" do
    order = delivery_order
    item, withdrawal = withdrawn_handover(order)
    params = handover_correction_params(item:, withdrawal:)
    statements = []
    subscriber = ->(_name, _start, _finish, _id, payload) { statements << payload[:sql].to_s }
    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      2.times do
        patch seller_order_b2c_handover_path(order), params: params
        assert_redirected_to seller_order_path(order)
        assert_equal I18n.t("invoicing.b2c_handover.corrected_with_invoice"), flash[:notice]
      end
    end
    assert_empty statements.grep(/payment_status|order_payment_records|SELECT\s+"orders"\.\*/i)
    ActsAsTenant.with_tenant(@shop) do
      correction = BillingB2cHandoverEvent.find_by!(order_id: order.id, action: "amend")
      invoice = BillingDocument.find_by!(b2c_order_id: order.id, kind: "invoice")
      assert_equal withdrawal.id, correction.original_event_id
      assert_equal correction.id, invoice.b2c_handover_event_id
      assert_equal 1, BillingDocument.where(b2c_order_id: order.id, kind: "invoice").count
      assert_empty BillingDocument.where(original_invoice_id: invoice.id)
    end
    get seller_order_b2c_invoice_path(order)
    assert_response :success
    assert_includes PDF::Reader.new(StringIO.new(response.body)).pages.first.text, BillingB2cInvoicePdf.marker
  end

  test "a corrected home handover remains recorded when customer facts are missing" do
    order = delivery_order(customer_kind: "unknown")
    item, withdrawal = withdrawn_handover(order)
    patch seller_order_b2c_handover_path(order), params: handover_correction_params(item:, withdrawal:)
    assert_redirected_to seller_order_path(order)
    assert_equal I18n.t("invoicing.b2c_handover.invoice_pending"), flash[:alert]
    ActsAsTenant.with_tenant(@shop) do
      assert_equal 1, BillingB2cHandoverEvent.where(order_id: order.id, action: "amend").count
      assert_empty BillingDocument.where(b2c_order_id: order.id, kind: "invoice")
    end
  end

  test "a corrected partial home handover does not issue an invoice" do
    order = delivery_order
    item, withdrawal = withdrawn_handover(order)
    patch seller_order_b2c_handover_path(order), params: handover_correction_params(item:, withdrawal:, quantity: "1")
    assert_redirected_to seller_order_path(order)
    assert_equal I18n.t("invoicing.b2c_handover.invoice_pending"), flash[:alert]
    ActsAsTenant.with_tenant(@shop) do
      assert_equal 1, BillingB2cHandoverEvent.where(order_id: order.id, action: "amend").count
      assert_empty BillingDocument.where(b2c_order_id: order.id, kind: "invoice")
    end
  end

  test "a corrected pickup handover does not automatically issue an invoice" do
    item, withdrawal = withdrawn_handover(@order, handover: @handover)
    patch seller_order_b2c_handover_path(@order), params: handover_correction_params(item:, withdrawal:)
    assert_redirected_to seller_order_path(@order)
    assert_equal I18n.t("invoicing.b2c_handover.corrected"), flash[:notice]
    ActsAsTenant.with_tenant(@shop) do
      assert_empty BillingDocument.where(b2c_order_id: @order.id, kind: "invoice")
    end
  end

  test "a corrected home handover stays unbilled when the invoice guard is disabled" do
    order = delivery_order
    item, withdrawal = withdrawn_handover(order)
    ENV[BillingB2cInvoiceWorkflow::FLAG] = "0"
    patch seller_order_b2c_handover_path(order), params: handover_correction_params(item:, withdrawal:)
    assert_redirected_to seller_order_path(order)
    assert_equal I18n.t("invoicing.b2c_handover.corrected"), flash[:notice]
    ActsAsTenant.with_tenant(@shop) do
      assert_equal 1, BillingB2cHandoverEvent.where(order_id: order.id, action: "amend").count
      assert_empty BillingDocument.where(b2c_order_id: order.id, kind: "invoice")
    end
  ensure
    ENV[BillingB2cInvoiceWorkflow::FLAG] = "1"
  end

  test "a corrected home handover by delivery staff leaves invoicing to the owner" do
    order = delivery_order
    item, withdrawal = withdrawn_handover(order)
    staff = synthetic_user
    ActsAsTenant.with_tenant(@shop) do
      membership = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      %w[orders deliveries].each do |permission|
        membership.permissions.create!(permission:, granted_by: @seller, granted_at: Time.current)
      end
    end
    sign_in_as(staff)
    Current.session.update!(selected_shop_id: @shop.id, shop_context_version: 1)
    patch seller_order_b2c_handover_path(order), params: handover_correction_params(item:, withdrawal:)
    assert_redirected_to seller_order_path(order)
    assert_equal I18n.t("invoicing.b2c_handover.invoice_pending"), flash[:alert]
    ActsAsTenant.with_tenant(@shop) do
      correction = BillingB2cHandoverEvent.find_by!(order_id: order.id, action: "amend")
      assert_equal staff.id, correction.actor_id
      assert_empty BillingDocument.where(b2c_order_id: order.id, kind: "invoice")
    end
  end

  test "a home handover remains recorded when missing customer facts block its invoice" do
    order = delivery_order(customer_kind: "unknown")
    item = ActsAsTenant.with_tenant(@shop) { order.order_items.sole }
    post seller_order_b2c_handover_path(order), params: { shop_context_version: 1,
      billing_b2c_handover: { request_key: SecureRandom.uuid, attested: "1",
        items: [ { order_item_id: item.id, quantity: item.quantity.to_s("F") } ] } }

    assert_redirected_to seller_order_path(order)
    assert_equal I18n.t("invoicing.b2c_handover.invoice_pending"), flash[:alert]
    ActsAsTenant.with_tenant(@shop) do
      assert_equal 1, BillingB2cHandoverEvent.where(order_id: order.id).count
      assert_equal 0, BillingDocument.where(b2c_order_id: order.id, kind: "invoice").count
    end
  end

  test "a home handover remains recorded when the issuer is not configured" do
    order = delivery_order
    item = ActsAsTenant.with_tenant(@shop) do
      BillingIssuerShop.where(shop_id: @shop.id).delete_all
      order.order_items.sole
    end
    post seller_order_b2c_handover_path(order), params: { shop_context_version: 1,
      billing_b2c_handover: { request_key: SecureRandom.uuid, attested: "1",
        items: [ { order_item_id: item.id, quantity: item.quantity.to_s("F") } ] } }

    assert_redirected_to seller_order_path(order)
    assert_equal I18n.t("invoicing.b2c_handover.invoice_pending"), flash[:alert]
    ActsAsTenant.with_tenant(@shop) do
      assert_equal 1, BillingB2cHandoverEvent.where(order_id: order.id).count
      assert_equal 0, BillingDocument.where(b2c_order_id: order.id, kind: "invoice").count
    end
  end

  test "the owner declares and reads one total credit without accessing payment data" do
    post seller_order_b2c_invoice_path(@order), params: invoice_params
    assert_equal I18n.t("invoicing.b2c_invoice.created"), flash[:notice]
    get seller_order_path(@order)
    assert_response :success
    assert_includes response.body, I18n.t("invoicing.b2c_credit.total_goods")

    params = credit_params
    statements = []
    subscriber = ->(_name, _start, _finish, _id, payload) { statements << payload[:sql] }
    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      2.times do
        post seller_order_b2c_credit_path(@order), params: params
        assert_redirected_to seller_order_path(@order)
        assert_equal I18n.t("invoicing.b2c_credit.created"), flash[:notice]
      end
      get seller_order_b2c_credit_path(@order)
    end
    assert_response :success
    assert_includes response.headers["Content-Disposition"], "avoir-TEST"
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_includes PDF::Reader.new(StringIO.new(response.body)).pages.first.text, I18n.t("invoicing.b2c_test_credit.marker")
    assert_empty statements.grep(/payment_status|order_payment_records|SELECT\s+"orders"\.\*/i)
    assert_equal 1, ActsAsTenant.with_tenant(@shop) { BillingDocument.where(kind: "credit").count }
  end

  test "a credit requires the complete declaration and is isolated by shop" do
    post seller_order_b2c_invoice_path(@order), params: invoice_params
    assert_equal I18n.t("invoicing.b2c_invoice.created"), flash[:notice]
    invalid = credit_params
    invalid[:billing_b2c_credit][:total_goods] = "0"
    post seller_order_b2c_credit_path(@order), params: invalid
    assert_response :bad_request
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { BillingDocument.where(kind: "credit").count }

    other = synthetic_user(seller: true)
    application = SellerApplication.create!(user: other, status: "accepted")
    shop = Shop.create!(user: other, seller_application: application, name: "Other synthetic shop")
    sign_in_as(other)
    Current.session.update!(selected_shop_id: shop.id, shop_context_version: 1)
    post seller_order_b2c_credit_path(@order), params: credit_params
    assert_response :not_found
    get seller_order_b2c_credit_path(@order)
    assert_response :not_found
  end

  test "a disabled credit guard blocks the credit route without blocking the order" do
    ENV[BillingB2cCreditWorkflow::FLAG] = "0"
    get seller_order_path(@order)
    assert_response :success
    post seller_order_b2c_credit_path(@order), params: credit_params
    assert_response :not_found
  ensure
    ENV[BillingB2cCreditWorkflow::FLAG] = "1"
  end

  test "customer downloads only issued marked documents without creating business records" do
    sign_in_as(@buyer)
    get order_b2c_invoice_path(@order)
    assert_response :not_found
    get order_b2c_credit_path(@order, 1)
    assert_response :not_found
    sign_in_as(@seller)
    Current.session.update!(selected_shop_id: @shop.id, shop_context_version: 1)
    post seller_order_b2c_invoice_path(@order), params: invoice_params
    assert_equal I18n.t("invoicing.b2c_invoice.created"), flash[:notice]
    post seller_order_b2c_credit_path(@order), params: credit_params
    assert_equal I18n.t("invoicing.b2c_credit.created"), flash[:notice]
    credit = ActsAsTenant.with_tenant(@shop) { BillingDocument.find_by!(kind: "credit") }

    sign_in_as(@buyer)
    statements = []
    subscriber = ->(_name, _start, _finish, _id, payload) { statements << payload[:sql] }
    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      get order_b2c_invoice_path(@order)
      assert_response :success
      assert_includes PDF::Reader.new(StringIO.new(response.body)).pages.first.text, BillingB2cInvoicePdf.marker
      assert_includes response.headers["Cache-Control"], "no-store"
      get order_b2c_credit_path(@order, credit)
      assert_response :success
      assert_includes PDF::Reader.new(StringIO.new(response.body)).pages.first.text, I18n.t("invoicing.b2c_test_credit.marker")
      assert_includes response.headers["Cache-Control"], "no-store"
    end
    assert_empty statements.grep(/\b(?:payment_status|order_payment_records)\b|SELECT\s+"orders"\.\*/i)
    assert_empty statements.grep(/\A\s*(INSERT|UPDATE|DELETE).*"(?:orders|billing_documents|billing_document_files|billing_b2c_handover_events|billing_email_consent_events)"/i)
    get order_path(@order)
    assert_response :success
    assert_includes response.body, I18n.t("invoicing.b2c_invoice.download")
    assert_includes response.body, I18n.t("invoicing.b2c_credit.customer_download", number: credit.number)
  end

  test "customer cannot retrieve another customer's documents across shops" do
    post seller_order_b2c_invoice_path(@order), params: invoice_params
    post seller_order_b2c_credit_path(@order), params: credit_params
    credit = ActsAsTenant.with_tenant(@shop) { BillingDocument.find_by!(kind: "credit") }
    other = synthetic_user(seller: true)
    application = SellerApplication.create!(user: other, status: "accepted")
    Shop.create!(user: other, seller_application: application, name: "Another synthetic shop")
    sign_in_as(other)
    get order_b2c_invoice_path(@order)
    assert_response :not_found
    get order_b2c_credit_path(@order, credit)
    assert_response :not_found
  end

  test "customer cannot retrieve another customer's document in the same shop" do
    post seller_order_b2c_invoice_path(@order), params: invoice_params
    sign_in_as(synthetic_user)
    get order_b2c_invoice_path(@order)
    assert_response :not_found
  end

  test "customer with a closed account cannot retrieve a document" do
    post seller_order_b2c_invoice_path(@order), params: invoice_params
    sign_in_as(@buyer)
    User.where(id: @buyer.id).update_all(account_closed_at: Time.current)
    get order_b2c_invoice_path(@order)
    assert_not response.successful?
  end

  test "customer access rechecks account closure after the initial order lookup" do
    post seller_order_b2c_invoice_path(@order), params: invoice_params
    sign_in_as(@buyer)
    entered = Queue.new
    proceed = Queue.new
    original = OrderActorLock.method(:call)
    OrderActorLock.define_singleton_method(:call) do |actor:, capability: :order|
      entered << true
      proceed.pop
      original.call(actor:, capability:)
    end
    worker = Thread.new { get order_b2c_invoice_path(@order) }
    Timeout.timeout(10) { entered.pop }
    User.where(id: @buyer.id).update_all(account_closed_at: Time.current)
    proceed << true
    Timeout.timeout(10) { worker.value }
    assert_not response.successful?
    assert_not_includes response.media_type.to_s, "application/pdf"
  ensure
    proceed << true if proceed && worker&.alive?
    worker&.join(10)
    OrderActorLock.define_singleton_method(:call, original) if original
  end

  test "customer access rechecks order ownership after the initial lookup" do
    post seller_order_b2c_invoice_path(@order), params: invoice_params
    other = synthetic_user
    sign_in_as(@buyer)
    entered = Queue.new
    proceed = Queue.new
    original = OrderActorLock.method(:call)
    OrderActorLock.define_singleton_method(:call) do |actor:, capability: :order|
      entered << true
      proceed.pop
      original.call(actor:, capability:)
    end
    worker = Thread.new { get order_b2c_invoice_path(@order) }
    Timeout.timeout(10) { entered.pop }
    ActsAsTenant.with_tenant(@shop) { Order.where(id: @order.id).update_all(user_id: other.id) }
    proceed << true
    Timeout.timeout(10) { worker.value }
    assert_response :not_found
    assert_not_includes response.media_type.to_s, "application/pdf"
  ensure
    proceed << true if proceed && worker&.alive?
    worker&.join(10)
    OrderActorLock.define_singleton_method(:call, original) if original
  end

  test "customer does not receive a historical or ambiguous invoice file" do
    post seller_order_b2c_invoice_path(@order), params: invoice_params
    ActsAsTenant.with_tenant(@shop) do
      invoice = BillingDocument.find_by!(b2c_order_id: @order.id, kind: "invoice")
      file = BillingDocumentFile.find_by!(billing_document_id: invoice.id)
      BillingDocumentFile.create!(shop_id: @shop.id, billing_document_id: invoice.id,
        kind: "specimen_pdf", media_type: "application/pdf", content: file.content,
        byte_size: file.byte_size, sha256: file.sha256, created_at: Time.current)
    end
    sign_in_as(@buyer)
    get order_b2c_invoice_path(@order)
    assert_response :service_unavailable
  end

  test "customer does not receive an archive that fails integrity verification" do
    post seller_order_b2c_invoice_path(@order), params: invoice_params
    post seller_order_b2c_credit_path(@order), params: credit_params
    invoice_file, credit_file = ActsAsTenant.with_tenant(@shop) do
      invoice = BillingDocument.find_by!(kind: "invoice")
      credit = BillingDocument.find_by!(kind: "credit")
      [ BillingDocumentFile.find_by!(billing_document_id: invoice.id),
        BillingDocumentFile.find_by!(billing_document_id: credit.id) ]
    end
    corrupted_id = invoice_file.id
    original = BillingDocumentFile.instance_method(:verified_bytes!)
    BillingDocumentFile.define_method(:verified_bytes!) do
      raise BillingDocumentFileArchive::IntegrityError if id == corrupted_id

      original.bind_call(self)
    end
    sign_in_as(@buyer)
    get order_b2c_invoice_path(@order)
    assert_response :service_unavailable
    get order_b2c_credit_path(@order, credit_file.billing_document_id)
    assert_response :service_unavailable
    corrupted_id = credit_file.id
    get order_b2c_invoice_path(@order)
    assert_response :success
    get order_b2c_credit_path(@order, credit_file.billing_document_id)
    assert_response :service_unavailable
  ensure
    BillingDocumentFile.define_method(:verified_bytes!, original) if original
  end

  test "customer cannot obtain a credit from a different order" do
    post seller_order_b2c_invoice_path(@order), params: invoice_params
    post seller_order_b2c_credit_path(@order), params: credit_params
    credit = ActsAsTenant.with_tenant(@shop) { BillingDocument.find_by!(kind: "credit") }
    other_order = delivery_order
    ActsAsTenant.with_tenant(@shop) do
      Current.set(session: @http_session) do
        BillingB2cHandover.record!(actor: @seller, order_id: other_order.id, request_key: SecureRandom.uuid,
          items: other_order.order_items.map { |item| { order_item_id: item.id, quantity: item.quantity.to_s("F") } })
        BillingB2cInvoiceWorkflow.issue!(actor: @seller, order_id: other_order.id, request_key: SecureRandom.uuid,
          pickup_invoice_requested: false)
      end
    end
    sign_in_as(@buyer)
    get order_b2c_credit_path(other_order, credit)
    assert_response :not_found
  end

  test "customer cannot access documents when the isolated test guard is off" do
    sign_in_as(@buyer)
    ENV[BillingB2cInvoiceWorkflow::FLAG] = "0"
    get order_b2c_invoice_path(@order)
    assert_response :not_found
    get order_b2c_credit_path(@order, 1)
    assert_response :not_found
    get order_path(@order)
    assert_response :success
    assert_not_includes response.body, I18n.t("invoicing.b2c_invoice.download")
  ensure
    ENV[BillingB2cInvoiceWorkflow::FLAG] = "1"
  end

  test "customer cannot retrieve a credit when only its guard is off" do
    post seller_order_b2c_invoice_path(@order), params: invoice_params
    post seller_order_b2c_credit_path(@order), params: credit_params
    credit = ActsAsTenant.with_tenant(@shop) { BillingDocument.find_by!(kind: "credit") }
    sign_in_as(@buyer)
    ENV[BillingB2cCreditWorkflow::FLAG] = "0"
    get order_b2c_invoice_path(@order)
    assert_response :success
    get order_b2c_credit_path(@order, credit)
    assert_response :not_found
  ensure
    ENV[BillingB2cCreditWorkflow::FLAG] = "1"
  end

  private
    def withdrawn_handover(order, handover: nil)
      ActsAsTenant.with_tenant(@shop) do
        Current.set(session: @http_session) do
          item = order.order_items.sole
          handover ||= BillingB2cHandover.record!(actor: @seller, order_id: order.id, request_key: SecureRandom.uuid,
            items: [ { order_item_id: item.id, quantity: item.quantity.to_s("F") } ])
          withdrawal = BillingB2cHandover.invalidate!(actor: @seller, order_id: order.id,
            request_key: SecureRandom.uuid, original_event_id: handover.id)
          [ item, withdrawal ]
        end
      end
    end

    def handover_correction_params(item:, withdrawal:, quantity: item.quantity.to_s("F"))
      { shop_context_version: 1, billing_b2c_handover: {
        request_key: SecureRandom.uuid, event_id: withdrawal.id, reason: "attestation_error", attested: "1",
        items: [ { order_item_id: item.id, quantity: } ]
      } }
    end

    def delivery_order(customer_kind: "consumer")
      ActsAsTenant.with_tenant(@shop) do
        point = FulfillmentPoint.create!(name: "Synthetic home delivery", mode: "delivery", location: "Synthetic")
        slot = point.fulfillment_slots.create!(shop: @shop, starts_at: 2.days.from_now,
          ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 10)
        @cart.cart_items.create!(product: @product, quantity: 2)
        Current.session = @buyer_session
        context = { "customer_kind" => customer_kind, "sale_country" => "france", "invoice_request" => "not_requested",
          "delivery_destination" => "home" }
        preview = OrderSubmission.prepare!(actor: @buyer, cart_id: @cart.id, slot_id: slot.id, b2c_context: context)
        order = OrderSubmission.call(actor: @buyer, accepted_token: preview.fetch(:token))
        Current.session = @seller_session
        OrderWorkflow.call(order_id: order.id, actor: @seller, action: "accept", idempotency_key: SecureRandom.uuid,
          final_fulfillment: order.summary.slice("point", "slot_id", "slot"), final_fulfillment_at: slot.starts_at.iso8601(6))
        %w[prepare dispatch].each do |action|
          OrderWorkflow.call(order_id: order.id, actor: @seller, action:, idempotency_key: SecureRandom.uuid)
        end
        Current.session = @http_session
        order
      end
    end

    def synthetic_user(seller: false)
      User.create!(email_address: "invoice-ui-#{SecureRandom.hex(6)}@example.test",
        password: "password", email_verified_at: Time.current, seller:)
    end

    def invoice_params
      { shop_context_version: 1,
        billing_b2c_invoice: { request_key: SecureRandom.uuid, pickup_invoice_requested: "1" } }
    end

    def credit_params
      { shop_context_version: 1, billing_b2c_credit: { request_key: SecureRandom.uuid,
        reason: "goods_returned", total_goods: "1", all_fees: "1" } }
    end
end
