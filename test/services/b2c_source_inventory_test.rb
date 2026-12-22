require "test_helper"
require_relative "../test_helpers/b2c_source_inventory"

class B2cSourceInventoryTest < ActiveSupport::TestCase
  self.fixture_table_names = []

  setup do
    @previous_inventory_flag = ENV["BILLING_B2C_INVENTORY_TEST"]
    @previous_facts_flag = ENV["BILLING_B2C_FACTS_TEST"]
    ENV["BILLING_B2C_INVENTORY_TEST"] = "1"
    ENV["BILLING_B2C_FACTS_TEST"] = "1"
    @owner = User.create!(email_address: "owner@example.com", password: "password",
      email_verified_at: Time.current, seller: true)
    @buyer = User.create!(email_address: "buyer@example.com", password: "password",
      email_verified_at: Time.current)
    application = SellerApplication.create!(user: @owner, status: "accepted")
    @shop = Shop.create!(user: @owner, seller_application: application, name: "Synthetic farm")
    @session = @owner.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 1)
    Current.session = @session
    ActsAsTenant.current_tenant = @shop
    point = FulfillmentPoint.create!(name: "Synthetic pickup", mode: "pickup", location: "Synthetic")
    slot = point.fulfillment_slots.create!(shop: @shop, starts_at: 2.days.from_now,
      ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 10)
    @order = Order.create!(user: @buyer, fulfillment_slot: slot, submission_key: SecureRandom.uuid,
      summary_digest: "synthetic", summary: { "point" => { "mode" => "pickup" }, "private" => "synthetic" },
      subtotal_cents: 500, fee_cents: 0, total_cents: 500)
    @product = Product.create!(name: "Synthetic product", unit_code: "piece", minimum_quantity: 1,
      quantity_step: 1, published: true)
  end

  teardown do
    ENV["BILLING_B2C_INVENTORY_TEST"] = @previous_inventory_flag
    ENV["BILLING_B2C_FACTS_TEST"] = @previous_facts_flag
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "returns recorded facts without concluding a consumer sale or invoice" do
    add_item(price_basis: "ttc", tax_rate_percent: BigDecimal("5.5"), tax_treatment: "taxable")

    result = inventory

    assert_equal :unestablished, result[:customer_context]
    assert_equal "pending", result[:payment_status]
    assert_empty result[:payment_transitions]
    assert_nil result[:confirmed_fulfillment_mode]
    assert_equal 500, result.dig(:amounts, :total_cents)
    assert_equal BigDecimal("5.5"), result[:items].sole[:tax_rate_percent]
    assert_includes result[:not_established], :consumer_status
    assert_includes result[:not_established], :invoice_request
    assert_includes result[:not_established], :payment_method
    assert_not_includes result.to_s, "synthetic"
  end

  test "reports missing fiscal fields and does not infer a delivery from an unconfirmed summary" do
    add_item
    result = inventory
    assert_nil result[:items].sole[:price_basis]
    assert_nil result[:items].sole[:tax_rate_percent]
    assert_nil result[:items].sole[:tax_treatment]
    assert_nil result[:amounts][:fee_price_basis]
    assert_nil result[:confirmed_fulfillment_mode]
  end

  test "distinguishes confirmed fulfillment and a recorded payment transition from payment method" do
    at = 1.day.from_now.change(usec: 0)
    Order.where(id: @order.id).update_all(status: "accepted",
      confirmed_fulfillment: { "point" => { "mode" => "pickup" } }, confirmed_fulfillment_at: at,
      payment_status: "paid")
    event = OrderEvent.create!(order: @order, actor: @owner, session_id: @session.id, actor_role: "seller",
      action: "mark_paid", from_status: "accepted", to_status: "accepted",
      operation: { "from_payment_status" => "pending", "to_payment_status" => "paid" })
    record = OrderPaymentRecord.capture!(event)

    result = inventory
    assert_equal "pickup", result[:confirmed_fulfillment_mode]
    assert_equal at, result[:confirmed_fulfillment_at]
    assert_equal "paid", result[:payment_status]
    assert_equal [ [ "mark_paid", record.occurred_at ] ], result[:payment_transitions]
    assert_includes result[:not_established], :payment_method
    assert_empty result[:items]
  end

  test "anonymized and professional contexts are distinct from an established consumer sale" do
    customer = ProfessionalCustomer.create!(name: "Synthetic customer", payment_terms: "Synthetic")
    Order.where(id: @order.id).update_all(professional_customer_id: customer.id)
    assert_equal :professional, inventory[:customer_context]

    Order.where(id: @order.id).update_all(professional_customer_id: nil, user_id: nil, fulfillment_slot_id: nil,
      submission_key: nil, summary_digest: nil, anonymized_at: Time.current)
    result = inventory
    assert result[:anonymized]
    assert_equal :unestablished, result[:customer_context]
  end

  test "refuses an unauthorized actor or another shop's order" do
    assert_raises(Pundit::NotAuthorizedError) { B2cSourceInventory.call(order_id: @order.id, actor: @buyer) }

    other_owner = User.create!(email_address: "other@example.com", password: "password",
      email_verified_at: Time.current, seller: true)
    other_application = SellerApplication.create!(user: other_owner, status: "accepted")
    other_shop = Shop.create!(user: other_owner, seller_application: other_application, name: "Other synthetic farm")
    other_order = ActsAsTenant.with_tenant(other_shop) do
      Order.create!(summary: { "private" => "synthetic" }, subtotal_cents: 0, fee_cents: 0, total_cents: 0,
        anonymized_at: Time.current)
    end
    assert_raises(ActiveRecord::RecordNotFound) { B2cSourceInventory.call(order_id: other_order.id, actor: @owner) }
    assert_raises(ActiveRecord::RecordNotFound) do
      BillingB2cFacts.call(order_id: other_order.id, actor: @owner, observations: [])
    end
  end

  test "requires the orders permission for staff in the selected shop" do
    membership = ShopStaffMembership.create!(user: @buyer, accepted_at: Time.current)
    Current.session = @buyer.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 1)

    assert_raises(Pundit::NotAuthorizedError) { B2cSourceInventory.call(order_id: @order.id, actor: @buyer) }
    membership.permissions.create!(shop: @shop, permission: "orders", granted_by: @owner, granted_at: Time.current)
    assert_equal :unestablished, B2cSourceInventory.call(order_id: @order.id, actor: @buyer)[:customer_context]
    membership.update!(status: "revoked", revoked_at: Time.current, revoked_by: @owner)
    assert_raises(Pundit::NotAuthorizedError) { B2cSourceInventory.call(order_id: @order.id, actor: @buyer) }
  end

  test "requires isolation and opt-in before reading business records" do
    statements = []
    subscriber = ->(_name, _start, _finish, _id, payload) { statements << payload[:sql] }
    ENV["BILLING_ISOLATED_TEST"] = "0"
    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      assert_raises(RuntimeError) { inventory }
    end
    assert_empty statements
    ENV["BILLING_ISOLATED_TEST"] = "1"
    ENV["BILLING_B2C_INVENTORY_TEST"] = "0"
    assert_raises(RuntimeError) { inventory }
  ensure
    ENV["BILLING_ISOLATED_TEST"] = "1"
  end

  test "does not write or consume billing document numbers" do
    add_item
    issuer = BillingIssuer.create!(legal_reference: "SYNTHETIC", legal_identity: { "name" => "Synthetic issuer" })
    connection = ActiveRecord::Base.connection
    before_documents = BillingDocument.count
    before_drafts = InvoiceDraft.count
    before_number = issuer.next_number
    before_sequence = connection.select_rows("SELECT last_value, is_called FROM billing_documents_id_seq")
    statements = []
    subscriber = ->(_name, _start, _finish, _id, payload) { statements << payload[:sql] }
    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") { inventory }

    assert_empty statements.grep(/\A\s*(?:INSERT|UPDATE|DELETE|TRUNCATE|ALTER|CREATE|DROP)\b|\bnextval\s*\(/i)
    assert_equal before_documents, BillingDocument.count
    assert_equal before_drafts, InvoiceDraft.count
    assert_equal before_number, issuer.reload.next_number
    assert_equal before_sequence, connection.select_rows("SELECT last_value, is_called FROM billing_documents_id_seq")
  end

  test "evaluates only explicit synthetic verified facts and leaves others unknown" do
    Order.where(id: @order.id).update_all(payment_status: "paid")
    empty = evaluate([])
    assert empty.facts.values.all? { |fact| fact.state == :unknown && fact.value.nil? }

    result = evaluate([
      observation(:consumer_status, :consumer),
      observation(:sale_country, :france),
      observation(:invoice_request, :not_requested, source: :customer_statement, verified: false)
    ])

    assert_equal @shop.id, result.shop_id
    assert_equal @order.id, result.order_id
    assert_equal :confirmed, result.facts[:consumer_status].state
    assert_equal :consumer, result.facts[:consumer_status].value
    assert_equal :confirmed, result.facts[:sale_country].state
    assert_equal :unknown, result.facts[:invoice_request].state
    assert_nil result.facts[:invoice_request].value
    assert_equal :customer_statement, result.facts[:invoice_request].claims.sole.source
    assert_equal :unknown, result.facts[:payment_method].state
    assert_equal :unknown, result.facts[:durable_contract_confirmation].state
    assert_not_includes result.facts.keys, :reporting_obligation
    assert_not_includes result.facts.keys, :invoice_required
  end

  test "reports conflicting verified or unverified observations without picking a winner" do
    result = evaluate([
      observation(:consumer_status, :consumer),
      observation(:consumer_status, :professional, source: :seller_statement, verified: false),
      observation(:sale_country, :france),
      observation(:sale_country, :other)
    ])

    %i[consumer_status sale_country].each do |field|
      assert_equal :contradictory, result.facts[field].state
      assert_nil result.facts[field].value
      assert_equal 2, result.facts[field].claims.size
    end
    assert_equal %i[consumer professional], result.facts[:consumer_status].claims.map(&:value)
  end

  test "rejects invalid facts and observations bound to another shop or order" do
    invalid = [
      observation(:consumer_status, :consumer, shop_id: @shop.id + 1),
      observation(:consumer_status, :consumer, order_id: @order.id + 1),
      observation(:consumer_status, :unknown),
      observation(:invoice_required, :requested),
      observation(:sale_country, :france, source: :unrecognized),
      observation(:sale_country, :france, verified: nil),
      { field: :sale_country, value: :france }
    ]
    invalid.each { |item| assert_raises(ArgumentError) { evaluate([ item ]) } }
    assert_raises(ArgumentError) { evaluate(nil) }
  end

  test "requires a valid selected shop and order permission for evaluation" do
    assert_raises(Pundit::NotAuthorizedError) do
      BillingB2cFacts.call(order_id: @order.id, actor: @buyer, observations: [])
    end
    membership = ShopStaffMembership.create!(user: @buyer, accepted_at: Time.current)
    Current.session = @buyer.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 1)
    assert_raises(Pundit::NotAuthorizedError) do
      BillingB2cFacts.call(order_id: @order.id, actor: @buyer, observations: [])
    end
    membership.permissions.create!(shop: @shop, permission: "orders", granted_by: @owner, granted_at: Time.current)
    assert_equal :unknown, BillingB2cFacts.call(order_id: @order.id, actor: @buyer, observations: [])
      .facts[:consumer_status].state
  end

  test "rejects evaluation before business reads without isolation or explicit opt in" do
    statements = []
    subscriber = ->(_name, _start, _finish, _id, payload) { statements << payload[:sql] }
    ENV["BILLING_ISOLATED_TEST"] = "0"
    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      assert_raises(RuntimeError) { evaluate([]) }
    end
    assert_empty statements
    ENV["BILLING_ISOLATED_TEST"] = "1"
    ENV["BILLING_B2C_FACTS_TEST"] = "0"
    assert_raises(RuntimeError) { evaluate([]) }
  ensure
    ENV["BILLING_ISOLATED_TEST"] = "1"
  end

  test "evaluation does not write or consume a document number" do
    issuer = BillingIssuer.create!(legal_reference: "SYNTHETIC", legal_identity: { "name" => "Synthetic issuer" })
    documents = BillingDocument.count
    drafts = InvoiceDraft.count
    number = issuer.next_number
    sequence = ActiveRecord::Base.connection.select_rows("SELECT last_value, is_called FROM billing_documents_id_seq")
    statements = []
    subscriber = ->(_name, _start, _finish, _id, payload) { statements << payload[:sql] }

    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      evaluate([ observation(:consumer_status, :consumer) ])
    end

    assert_empty statements.grep(/\A\s*(?:INSERT|UPDATE|DELETE|TRUNCATE|ALTER|CREATE|DROP)\b|\bnextval\s*\(/i)
    assert_equal documents, BillingDocument.count
    assert_equal drafts, InvoiceDraft.count
    assert_equal number, issuer.reload.next_number
    assert_equal sequence, ActiveRecord::Base.connection.select_rows("SELECT last_value, is_called FROM billing_documents_id_seq")
  end

  private
    def evaluate(observations)
      BillingB2cFacts.call(order_id: @order.id, actor: @owner, observations: observations)
    end

    def observation(field, value, source: :manual_review, verified: true, shop_id: @shop.id, order_id: @order.id)
      BillingB2cFacts::Observation.new(shop_id: shop_id, order_id: order_id, field: field, value: value,
        source: source, verified: verified)
    end

    def inventory
      B2cSourceInventory.call(order_id: @order.id, actor: @owner)
    end

    def add_item(**attributes)
      @order.order_items.create!({ product: @product, product_name: "Synthetic product", unit_code: "piece",
        quantity: 1, minimum_quantity: 1, quantity_step: 1, unit_price_cents: 500,
        line_total_cents: 500, price_rule: {} }.merge(attributes))
    end
end
