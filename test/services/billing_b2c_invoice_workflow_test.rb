unless ENV["RAILS_ENV"] == "test" && ENV["BILLING_ISOLATED_TEST"] == "1" &&
    ENV["BILLING_B2C_INVOICE_WORKFLOW_TEST"] == "1"
  raise "B2C invoice tests require the explicit disposable isolated runner"
end
require_relative "../../config/environment"
require_relative "../../lib/billing_isolated_schema_guard"
BillingIsolatedSchemaGuard.verify!
require "test_helper"
require_relative "../support/billing_issuer_assignment_stub"
require "timeout"

class BillingB2cInvoiceWorkflowTest < ActiveSupport::TestCase
  include BillingIssuerAssignmentStub
  self.fixture_table_names = []
  self.use_transactional_tests = false
  parallelize(workers: 1)

  setup do
    BillingIsolatedSchemaGuard.verify!
    Current.reset
    ActsAsTenant.current_tenant = nil
    flag_names = %w[
      BILLING_ISOLATED_TEST BILLING_B2C_INVOICE_WORKFLOW_TEST BILLING_B2C_HANDOVER_TEST
      BILLING_B2C_CHECKOUT_TEST BILLING_B2C_FISCAL_CALCULATION_TEST
    ]
    @previous_flags = flag_names.to_h { |name| [ name, ENV[name] ] }
    @previous_billing = Rails.configuration.x.billing_enabled
    ENV["BILLING_ISOLATED_TEST"] = "1"
    ENV["BILLING_B2C_INVOICE_WORKFLOW_TEST"] = "1"
    ENV["BILLING_B2C_HANDOVER_TEST"] = "1"
    ENV["BILLING_B2C_CHECKOUT_TEST"] = "1"
    ENV["BILLING_B2C_FISCAL_CALCULATION_TEST"] = "1"
    Rails.configuration.x.billing_enabled = true

    @seller = synthetic_user(seller: true)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Synthetic B2C shop")
    @seller_session = @seller.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 1)
    @context = {
      "customer_kind" => "consumer",
      "sale_country" => "france",
      "invoice_request" => "requested",
      "delivery_destination" => "not_applicable"
    }

    shop_scope do
      Current.session = @seller_session
      @product = Product.create!(shop: @shop, name: "Synthetic B2C product", unit_code: "piece",
        minimum_quantity: 1, quantity_step: 1, published: true,
        tax_rate_percent: BigDecimal("20"), tax_treatment: "taxable")
      ProductPriceRule.create!(shop: @shop, product: @product, created_by: @seller,
        price_cents: 120, price_basis: "ttc", gross_unit_ht_cents: 100)
      ProductInventory.adjust!(product: @product, quantity: 100, movement_type: "receipt",
        reason: "Synthetic test stock", actor: @seller)
      @issuer = BillingIssuer.create!(shop: @shop, legal_reference: "SYNTHETIC-#{SecureRandom.uuid}",
        legal_identity: { "name" => "Synthetic issuer", "address" => "Synthetic address" })
      BillingIssuerShop.create!(shop: @shop, billing_issuer: @issuer)
    end
    Current.reset
  end

  teardown do
    @previous_flags.each { |name, value| ENV[name] = value }
    Rails.configuration.x.billing_enabled = @previous_billing
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "refuses before inspecting arguments or issuing SQL when test access is disabled" do
    ENV[BillingB2cInvoiceWorkflow::FLAG] = "0"
    actor = Object.new
    actor.define_singleton_method(:is_a?) { |_type| raise "actor inspected before the test guard" }
    statements = []
    subscriber = ->(_name, _start, _finish, _id, payload) { statements << payload[:sql] }

    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      assert_raises(BillingB2cInvoiceWorkflow::Unavailable) do
        BillingB2cInvoiceWorkflow.issue!(actor:, order_id: 1, request_key: SecureRandom.uuid,
          pickup_invoice_requested: true)
      end
    end
    assert_empty statements
  end

  test "availability is a boolean and checks test guards before business reads" do
    statements = []
    subscriber = ->(_name, _start, _finish, _id, payload) { statements << payload[:sql] }

    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      assert_equal true, BillingB2cInvoiceWorkflow.available?
    end
    assert_empty statements.grep(/FROM\s+"?(orders|order_items|billing_documents|billing_document_files)\b/i)
    ENV[BillingB2cInvoiceWorkflow::FLAG] = "0"
    statements.clear

    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      assert_equal false, BillingB2cInvoiceWorkflow.available?
    end
    assert_empty statements
  end

  test "refuses an issuer assigned from another shop without consuming a number" do
    order, = create_handed_over_order!
    other_issuer = create_other_billing_issuer!
    before_number = shop_scope { @issuer.reload.next_number }
    other_number = ActsAsTenant.with_tenant(other_issuer.shop) { other_issuer.reload.next_number }

    with_issuer_assignment(shop: @shop, issuer: other_issuer) do
      assert_raises(ActiveRecord::RecordNotFound) { issue(order) }
    end
    shop_scope do
      assert_equal before_number, @issuer.reload.next_number
      assert_empty BillingDocument.where(b2c_order_id: order.id)
    end
    ActsAsTenant.with_tenant(other_issuer.shop) { assert_equal other_number, other_issuer.reload.next_number }
  end

  test "issues a marked invoice without reading payment data or changing the sale" do
    order, handover = create_handed_over_order!
    key = SecureRandom.uuid
    order_before = shop_scope do
      Order.where(id: order.id).pick(:status, :updated_at, :subtotal_cents, :fee_cents, :total_cents)
    end
    items_before = shop_scope do
      OrderItem.where(order_id: order.id).order(:id).pluck(:id, :quantity, :unit_price_cents, :line_total_cents)
    end
    payment_records_before = shop_scope { OrderPaymentRecord.count }
    statements = []
    subscriber = ->(_name, _start, _finish, _id, payload) { statements << payload[:sql] }
    document = nil

    shop_scope do
      Current.set(session: @seller_session) do
        ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
          document = BillingB2cInvoiceWorkflow.issue!(actor: @seller, order_id: order.id, request_key: key,
            pickup_invoice_requested: true)
        end
      end
    end

    assert_equal "invoice", document.kind
    assert_equal order.id, document.b2c_order_id
    assert_equal handover.id, document.b2c_handover_event_id
    assert_equal "b2c_test_invoice_v1", document.snapshot.fetch("format")
    assert_equal true, document.snapshot.fetch("test")
    assert_equal true, document.snapshot.fetch("not_valid")
    assert_equal key, document.snapshot.fetch("request_key")
    file = shop_scope { BillingDocumentFile.find_by!(billing_document_id: document.id) }
    assert_equal "synthetic_original_pdf", file.kind
    pages = PDF::Reader.new(StringIO.new(file.verified_bytes!)).pages
    assert_not_empty pages
    pages.each do |page|
      assert_includes page.text, BillingB2cInvoicePdf.marker
      assert_includes page.text, "NON VALABLE"
    end
    assert_empty statements.grep(/payment_status|order_payment_records/i)
    assert_empty statements.grep(/SELECT\s+"orders"\.\*/i)
    order_after = shop_scope do
      Order.where(id: order.id).pick(:status, :updated_at, :subtotal_cents, :fee_cents, :total_cents)
    end
    items_after = shop_scope do
      OrderItem.where(order_id: order.id).order(:id).pluck(:id, :quantity, :unit_price_cents, :line_total_cents)
    end
    assert_equal order_before, order_after
    assert_equal items_before, items_after
    assert_equal payment_records_before, shop_scope { OrderPaymentRecord.count }
    assert_equal shop_scope { @issuer.reload.next_number }, document.number + 1
  end

  test "an active handover permits issuance before delivery and after it without a transition" do
    %w[ready in_delivery delivered].each do |status|
      order, = create_handed_over_order!(status:)
      document = issue(order, pickup_invoice_requested: true)
      assert_equal status, shop_scope { Order.find(order.id).status }
      assert_equal order.id, document.b2c_order_id
    end
  end

  test "the test PDF repeats its invalidity marker on every page" do
    long_name = "Synthetic product " * 36
    fiscal = {
      "lines" => Array.new(14) do
        { "quantity" => "1".encode(Encoding::US_ASCII), "commercial_cents" => 120,
          "item" => { "product_name" => long_name } }
      end,
      "fees" => [],
      "totals" => { "rates" => [], "total_cents" => 1_680 }
    }
    shop_scope do
      document = BillingDocument.new(kind: "invoice", number: 73)
      bytes = BillingB2cInvoicePdf.render(document:, shop_name: "Synthetic shop",
        fulfillment: { "mode" => "pickup" }, fiscal:)
      pages = PDF::Reader.new(StringIO.new(BillingB2cInvoicePdf.verify!(bytes))).pages

      assert_operator pages.size, :>, 1
      page_text = pages.map(&:text).join.gsub(/\s+/, "")
      assert_includes page_text, long_name.gsub(/\s+/, "")
      pages.each do |page|
        assert_includes page.text, "TEST"
        assert_includes page.text, "NON VALABLE"
      end
    end
  end

  test "rejects PDF text that the configured font cannot represent" do
    shop_scope do
      document = BillingDocument.new(kind: "invoice", number: 73)
      fiscal = { "lines" => [], "fees" => [], "totals" => { "rates" => [], "total_cents" => 0 } }

      assert_raises(BillingDocumentFileArchive::InvalidFile) do
        BillingB2cInvoicePdf.render(document:, shop_name: "Synthetic \u{10ffff}",
          fulfillment: { "mode" => "pickup" }, fiscal:)
      end
    end
  end

  test "serializes issuance behind a concurrent handover invalidation" do
    order, handover = create_handed_over_order!
    invalidation_ready = Queue.new
    release_invalidation = Queue.new
    invoice_pid = Queue.new
    invalidator = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        shop_scope do
          Current.set(session: @seller_session) do
            BillingB2cHandoverAccess.with_order!(actor_id: @seller.id, order_id: order.id) do
              event = BillingB2cHandover.invalidate!(actor: @seller, order_id: order.id,
                request_key: SecureRandom.uuid, original_event_id: handover.id)
              invalidation_ready << event
              release_invalidation.pop
              event
            end
          end
        end
      end
    ensure
      Current.reset
      ActsAsTenant.current_tenant = nil
    end
    invoice_thread = nil

    begin
      withdrawal = Timeout.timeout(10) { invalidation_ready.pop }
      invoice_thread = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          invoice_pid << connection.select_value("SELECT pg_backend_pid()").to_i
          begin
            issue(order)
          rescue StandardError => error
            error
          end
        end
      ensure
        Current.reset
        ActsAsTenant.current_tenant = nil
      end
      pid = Timeout.timeout(10) { invoice_pid.pop }
      Timeout.timeout(10) do
        blocked = false
        until blocked
          unless invoice_thread.alive?
            raise "invoice request exited before waiting: #{invoice_thread.value.inspect}"
          end
          blocked = ActiveRecord::Base.connection_pool.with_connection do |connection|
            connection.uncached do
              connection.select_value(
                "SELECT cardinality(pg_catalog.pg_blocking_pids(#{pid})) > 0"
              ) == true
            end
          end
          sleep 0.01 unless blocked
        end
      end
      release_invalidation << true

      assert_equal "invalidate", withdrawal.action
      error = invoice_thread.value
      assert_instance_of BillingB2cInvoiceWorkflow::Invalid, error
      assert_equal :handover_invalidated, error.code
      assert_empty shop_scope { BillingDocument.where(b2c_order_id: order.id).to_a }
    ensure
      release_invalidation << true
      invalidator.join
      invoice_thread&.join
    end
  end

  test "strict replay and later owner read survive a handover invalidation and order changes" do
    order, handover = create_handed_over_order!
    key = SecureRandom.uuid
    first = issue(order, key:)
    withdrawal = shop_scope do
      Current.set(session: @seller_session) do
        BillingB2cHandover.invalidate!(actor: @seller, order_id: order.id,
          request_key: SecureRandom.uuid, original_event_id: handover.id)
      end
    end
    assert_equal "invalidate", withdrawal.action

    replay = issue(order, key:)

    assert_equal first.id, replay.id
    assert_equal first.number, replay.number
    assert_equal first.snapshot, replay.snapshot
    assert_equal 1, shop_scope { BillingDocument.where(b2c_order_id: order.id).count }
    file = shop_scope { BillingDocumentFile.find_by!(billing_document_id: replay.id) }
    pages = PDF::Reader.new(StringIO.new(BillingB2cInvoicePdf.verify!(file.verified_bytes!))).pages
    assert_not_empty pages
    pages.each { |page| assert_includes page.text, BillingB2cInvoicePdf.marker }

    shop_scope do
      Order.where(id: order.id).update_all(status: "cancelled", fee_price_basis: "ht", summary: {})
      future_owner = synthetic_user(seller: true)
      Shop.where(id: @shop.id).update_all(user_id: future_owner.id)
      session = future_owner.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 1)
      @future_owner = future_owner
      @future_owner_session = session
    end
    bytes = shop_scope do
      Current.set(session: @future_owner_session) do
        BillingB2cInvoiceWorkflow.read!(actor: @future_owner, order_id: order.id)
      end
    end
    assert_instance_of String, bytes
    assert_equal Encoding::BINARY, bytes.encoding
    assert_equal file.verified_bytes!, bytes
  end

  test "refuses a new invoice when the attestation was withdrawn before issuance" do
    order, handover = create_handed_over_order!
    shop_scope do
      Current.set(session: @seller_session) do
        BillingB2cHandover.invalidate!(actor: @seller, order_id: order.id,
          request_key: SecureRandom.uuid, original_event_id: handover.id)
      end
    end
    next_number = shop_scope { @issuer.reload.next_number }

    error = assert_raises(BillingB2cInvoiceWorkflow::Invalid) { issue(order) }

    assert_equal :handover_invalidated, error.code
    assert_equal next_number, shop_scope { @issuer.reload.next_number }
    assert_empty shop_scope { BillingDocument.where(b2c_order_id: order.id).to_a }
  end

  test "an invoice issued after a corrected withdrawal remains readable" do
    order, handover = create_handed_over_order!
    correction = shop_scope do
      Current.set(session: @seller_session) do
        withdrawal = BillingB2cHandover.invalidate!(actor: @seller, order_id: order.id,
          request_key: SecureRandom.uuid, original_event_id: handover.id)
        items = handover.items.map { |item| { order_item_id: item.fetch("order_item_id"), quantity: item.fetch("quantity") } }
        BillingB2cHandover.amend!(actor: @seller, order_id: order.id, request_key: SecureRandom.uuid,
          original_event_id: withdrawal.id, reason: "attestation_error", items:)
      end
    end
    document = issue(order)
    assert_equal correction.id, document.b2c_handover_event_id
    bytes = shop_scope do
      Current.set(session: @seller_session) { BillingB2cInvoiceWorkflow.read!(actor: @seller, order_id: order.id) }
    end
    assert_equal shop_scope { BillingDocumentFile.find_by!(billing_document_id: document.id).verified_bytes! }, bytes
    credit = shop_scope do
      Current.set(session: @seller_session) do
        BillingB2cCreditWorkflow.issue!(actor: @seller, order_id: order.id, invoice_id: document.id,
          request_key: SecureRandom.uuid, reason: "goods_returned", total_goods: true, all_fees: true)
      end
    end
    assert_equal document.id, credit.original_invoice_id
  end

  test "requires explicit French consumer evidence and compatible fulfillment declarations" do
    cases = [
      [ { "customer_kind" => "unknown", "sale_country" => "france", "invoice_request" => "requested" },
        "pickup", true, :consumer_or_country_unconfirmed ],
      [ { "customer_kind" => "consumer", "sale_country" => "other", "invoice_request" => "requested" },
        "pickup", true, :consumer_or_country_unconfirmed ],
      [ @context.merge("invoice_request" => "not_requested"), "pickup", false, :pickup_not_requested ],
      [ @context.merge("delivery_destination" => "home"), "pickup", true, :fulfillment_context_conflict ],
      [ @context.merge("delivery_destination" => "other"), "delivery", false, :home_delivery_not_established ],
      [ @context.except("delivery_destination"), "delivery", false, :home_delivery_not_established ]
    ]
    cases.each do |context, mode, pickup_invoice_requested, expected_code|
      order, = create_handed_over_order!(context:, mode:)
      error = assert_raises(BillingB2cInvoiceWorkflow::Invalid) do
        issue(order, pickup_invoice_requested:)
      end
      assert_equal expected_code, error.code
      assert_empty shop_scope { BillingDocument.where(b2c_order_id: order.id).to_a }
    end
  end

  test "accepts a seller request at pickup even when checkout did not request an invoice" do
    %w[not_requested unknown].each do |request|
      order, = create_handed_over_order!(context: @context.merge("invoice_request" => request))
      document = issue(order, pickup_invoice_requested: true)
      assert_equal "pickup", document.snapshot.dig("fulfillment", "mode")
      declaration = document.snapshot.fetch("pickup_invoice_request")
      assert_equal [ true, @seller.id ], declaration.values_at("requested", "actor_id")
      assert Time.iso8601(declaration.fetch("declared_at"))
    end
  end

  test "accepts an explicit signed checkout request at pickup without a seller attestation" do
    order, = create_handed_over_order!(context: @context)

    document = issue(order, pickup_invoice_requested: false)

    assert_equal false, document.snapshot.dig("pickup_invoice_request", "requested")
    assert_equal "requested", order.summary.dig("b2c_document_context", "invoice_request")
  end

  test "refuses a confirmed fulfillment mode that contradicts the signed checkout mode" do
    order, = create_handed_over_order!(
      context: @context.merge("delivery_destination" => "home"), mode: "delivery"
    )
    contradicted = order.confirmed_fulfillment.deep_dup
    contradicted["point"]["mode"] = "pickup"
    shop_scope { Order.where(id: order.id).update_all(confirmed_fulfillment: contradicted) }

    error = assert_raises(BillingB2cInvoiceWorkflow::Invalid) do
      issue(order, pickup_invoice_requested: false)
    end
    assert_equal :fulfillment_confirmation_mismatch, error.code
  end

  test "refuses a fee basis that differs from the accepted order snapshot" do
    order, = create_handed_over_order!
    shop_scope { Order.where(id: order.id).update_all(fee_price_basis: "ht") }

    error = assert_raises(BillingB2cInvoiceWorkflow::Invalid) { issue(order) }

    assert_equal :fee_basis_mismatch, error.code
    assert_empty shop_scope { BillingDocument.where(b2c_order_id: order.id).to_a }
  end

  test "refuses a fiscal TTC total above the accepted total for HT-priced products" do
    order, = create_handed_over_order!(product: ht_product!)
    confirmation = shop_scope { BillingB2cOrderConfirmation.find_by!(order_id: order.id) }
    fiscal = shop_scope do
      BillingB2cFiscalCalculation.invoice!(order: Order.includes(:order_items).find(order.id))
    end
    assert_equal order.total_cents, confirmation.snapshot.fetch("total_cents")
    assert_operator fiscal.dig("totals", "total_cents"), :>, order.total_cents
    next_number = shop_scope { @issuer.reload.next_number }

    error = assert_raises(BillingB2cInvoiceWorkflow::Invalid) { issue(order) }

    assert_equal :fiscal_source_mismatch, error.code
    assert_equal next_number, shop_scope { @issuer.reload.next_number }
    assert_empty shop_scope { BillingDocument.where(b2c_order_id: order.id).to_a }
  end

  test "only the selected active seller owner may issue or read a B2C invoice" do
    order, = create_handed_over_order!
    staff = synthetic_user
    session = nil
    shop_scope do
      membership = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      membership.permissions.create!(shop: @shop, permission: "deliveries", granted_by: @seller,
        granted_at: Time.current)
      session = staff.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 1)
    end

    shop_scope do
      Current.set(session:) do
        assert_raises(Pundit::NotAuthorizedError) do
          BillingB2cInvoiceWorkflow.issue!(actor: staff, order_id: order.id,
            request_key: SecureRandom.uuid, pickup_invoice_requested: true)
        end
      end
    end
    document = issue(order)
    shop_scope do
      Current.set(session:) do
        assert_raises(Pundit::NotAuthorizedError) do
          BillingB2cInvoiceWorkflow.read!(actor: staff, order_id: order.id)
        end
      end
    end
    shop_scope do
      ShopStaffMembership.find_by!(shop_id: @shop.id, user_id: staff.id)
        .update!(status: "revoked", revoked_at: Time.current, revoked_by: @seller)
    end
    shop_scope do
      Current.set(session:) do
        assert_raises(Pundit::NotAuthorizedError) do
          BillingB2cInvoiceWorkflow.read!(actor: staff, order_id: order.id)
        end
      end
    end
    assert_equal 1, shop_scope { BillingDocument.where(b2c_order_id: order.id).count }
    assert_equal document.id, shop_scope { BillingDocument.find_by!(b2c_order_id: order.id).id }
  end

  test "SQL immutability triggers protect documents, files, confirmations, and handovers" do
    assert_equal true, BillingB2cInvoiceWorkflow.available?
    order, handover = create_handed_over_order!
    document = issue(order)
    file = shop_scope { BillingDocumentFile.find_by!(billing_document_id: document.id) }
    confirmation = shop_scope { BillingB2cOrderConfirmation.find_by!(order_id: order.id) }

    assert_raises(ActiveRecord::StatementInvalid) do
      shop_scope { BillingDocument.where(id: document.id).update_all(number: document.number + 1) }
    end
    assert_raises(ActiveRecord::StatementInvalid) do
      shop_scope { BillingDocumentFile.where(id: file.id).update_all(created_at: Time.current + 1.second) }
    end
    assert_raises(ActiveRecord::StatementInvalid) do
      shop_scope { BillingB2cOrderConfirmation.where(id: confirmation.id).update_all(snapshot: {}) }
    end
    assert_raises(ActiveRecord::StatementInvalid) do
      shop_scope do
        BillingB2cHandoverEvent.where(id: handover.id).update_all(occurred_at: handover.occurred_at + 1.second)
      end
    end
  end

  test "issues at home delivery only when checkout and confirmation agree" do
    delivery_order, = create_handed_over_order!(
      context: @context.merge("invoice_request" => "not_requested", "delivery_destination" => "home"),
      mode: "delivery"
    )
    delivery = issue(delivery_order, pickup_invoice_requested: false)
    assert_equal "delivery", delivery.snapshot.dig("fulfillment", "mode")
    assert_equal "home", delivery.snapshot.dig("fulfillment", "delivery_destination")
  end

  test "blocks pending cancellation, price, or fulfillment changes" do
    %i[cancellation price fulfillment].each do |change|
      order, = create_handed_over_order!
      add_pending_change!(order:, change:)
      error = assert_raises(BillingB2cInvoiceWorkflow::Invalid) { issue(order) }
      assert_equal :pending_order_change, error.code
      assert_empty shop_scope { BillingDocument.where(b2c_order_id: order.id).to_a }
    end
  end

  test "rolls back document, file, and shared issuer number when PDF generation fails" do
    order, = create_handed_over_order!
    next_number = shop_scope { @issuer.reload.next_number }
    before_documents = shop_scope { BillingDocument.count }
    original_renderer = BillingB2cInvoicePdf.method(:render)
    BillingB2cInvoicePdf.define_singleton_method(:render) { |**| raise "synthetic PDF failure" }
    begin
      assert_raises(RuntimeError) { issue(order) }
    ensure
      BillingB2cInvoicePdf.define_singleton_method(:render, original_renderer)
    end

    assert_equal before_documents, shop_scope { BillingDocument.count }
    assert_equal next_number, shop_scope { @issuer.reload.next_number }
    assert_empty shop_scope { BillingDocumentFile.where(shop_id: @shop.id).to_a }
  end

  test "replay rejects changed request data and an unmarked or historical archive file" do
    order, = create_handed_over_order!
    document = issue(order)
    error = assert_raises(BillingB2cInvoiceWorkflow::Invalid) do
      issue(order, key: SecureRandom.uuid)
    end
    assert_equal :invoice_exists, error.code

    other_order, = create_handed_over_order!
    error = assert_raises(BillingB2cInvoiceWorkflow::Invalid) do
      issue(other_order, key: document.request_key)
    end
    assert_equal :handover_missing_or_invalid, error.code
    assert_empty shop_scope { BillingDocument.where(b2c_order_id: other_order.id).to_a }

    file = shop_scope { BillingDocumentFile.find_by!(billing_document_id: document.id) }
    shop_scope do
      BillingDocumentFile.create!(shop_id: @shop.id, billing_document_id: document.id,
        kind: "specimen_pdf", media_type: "application/pdf", content: file.content,
        byte_size: file.byte_size, sha256: file.sha256, created_at: Time.current)
    end
    assert_raises(BillingDocumentFileArchive::InvalidFile) { issue(order, key: document.request_key) }
    shop_scope do
      Current.set(session: @seller_session) do
        assert_raises(BillingDocumentFileArchive::InvalidFile) do
          BillingB2cInvoiceWorkflow.read!(actor: @seller, order_id: order.id)
        end
      end
    end
    assert_raises(BillingDocumentFileArchive::InvalidFile) do
      BillingB2cInvoicePdf.verify!(Prawn::Document.new.render)
    end
  end

  test "replay compares the seller pickup declaration and rejects a different actor" do
    order, = create_handed_over_order!
    document = issue(order, pickup_invoice_requested: true)
    error = assert_raises(BillingB2cInvoiceWorkflow::Invalid) do
      issue(order, key: document.request_key, pickup_invoice_requested: false)
    end
    assert_equal :request_key_conflict, error.code

    staff = synthetic_user
    session = nil
    shop_scope do
      membership = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      membership.permissions.create!(shop: @shop, permission: "deliveries", granted_by: @seller,
        granted_at: Time.current)
      session = staff.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 1)
    end
    shop_scope do
      Current.set(session:) do
        assert_raises(Pundit::NotAuthorizedError) do
          BillingB2cInvoiceWorkflow.issue!(actor: staff, order_id: order.id,
            request_key: document.request_key, pickup_invoice_requested: true)
        end
      end
    end
  end

  private
    def synthetic_user(seller: false)
      User.create!(email_address: "b2c-invoice-#{SecureRandom.uuid}@example.test",
        password: "synthetic-password", email_verified_at: Time.current, seller:)
    end

    def create_handed_over_order!(context: @context, mode: "pickup", status: "ready", product: @product)
      shop_scope do
        buyer = synthetic_user
        buyer_session = buyer.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 1)
        point = FulfillmentPoint.create!(shop: @shop, name: "Synthetic B2C #{mode}",
          mode:, location: "Synthetic location", fee_cents: 0)
        slot = point.fulfillment_slots.create!(shop: @shop, starts_at: 2.days.from_now,
          ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 10)
        cart = Cart.create!(user: buyer)
        cart.cart_items.create!(product:, quantity: 2)
        Current.session = buyer_session
        preview = OrderSubmission.prepare!(actor: buyer, cart_id: cart.id, slot_id: slot.id, b2c_context: context)
        order = OrderSubmission.call(actor: buyer, accepted_token: preview.fetch(:token))

        Current.session = @seller_session
        fulfillment = order.summary.slice("point", "slot_id", "slot")
        Order.where(id: order.id).update_all(status: "ready", confirmed_fulfillment: fulfillment,
          confirmed_fulfillment_at: Time.current)
        order.reload
        handover = BillingB2cHandover.record!(actor: @seller, order_id: order.id, request_key: SecureRandom.uuid,
          items: order.order_items.map { |item| { order_item_id: item.id, quantity: item.quantity.to_s("F") } })
        Order.where(id: order.id).update_all(status:)
        [ order.reload, handover ]
      end
    end

    def ht_product!
      shop_scope do
        Current.set(session: @seller_session) do
          product = Product.create!(shop: @shop, name: "Synthetic HT product", unit_code: "piece",
            minimum_quantity: 1, quantity_step: 1, published: true,
            tax_rate_percent: BigDecimal("20"), tax_treatment: "taxable")
          ProductPriceRule.create!(shop: @shop, product:, created_by: @seller, price_cents: 100,
            price_basis: "ht", gross_unit_ht_cents: 100)
          ProductInventory.adjust!(product:, quantity: 100, movement_type: "receipt",
            reason: "Synthetic test stock", actor: @seller)
          product
        end
      end
    end

    def add_pending_change!(order:, change:)
      shop_scope do
        case change
        when :cancellation
          OrderCancellationRequest.create!(shop: @shop, order:, requested_by: order.user)
        when :price
          item = order.order_items.sole
          OrderPriceProposal.create!(shop: @shop, order:, order_item: item,
            old_unit_price_cents: item.unit_price_cents, new_unit_price_cents: item.unit_price_cents + 1,
            old_line_total_cents: item.line_total_cents, new_line_total_cents: item.line_total_cents + 2,
            old_price_rule: item.price_rule)
        when :fulfillment
          fulfillment = order.summary.slice("point", "slot_id", "slot")
          OrderFulfillmentProposal.create!(shop: @shop, order:, source_slot: order.fulfillment_slot,
            target_slot: order.fulfillment_slot, source_revision: order.fulfillment_revision,
            original_fulfillment: fulfillment, proposed_fulfillment: fulfillment.deep_dup,
            final_fulfillment_at: Time.current, reason: "Synthetic pending change")
        else
          raise ArgumentError, "Unknown synthetic change"
        end
      end
    end

    def issue(order, key: SecureRandom.uuid, pickup_invoice_requested: true)
      shop_scope do
        Current.set(session: @seller_session) do
          BillingB2cInvoiceWorkflow.issue!(actor: @seller, order_id: order.id, request_key: key,
            pickup_invoice_requested:)
        end
      end
    end

    def shop_scope(&block)
      ActsAsTenant.with_tenant(@shop, &block)
    end
end
