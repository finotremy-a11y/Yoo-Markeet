unless ENV["RAILS_ENV"] == "test" && ENV["BILLING_ISOLATED_TEST"] == "1" &&
    ENV["BILLING_B2C_HANDOVER_TEST"] == "1"
  raise "B2C handover tests require the explicit disposable isolated runner"
end
require_relative "../../../config/environment"
require_relative "../../../lib/billing_isolated_schema_guard"
BillingIsolatedSchemaGuard.verify!
require "test_helper"
require "test_helpers/professional_scenario_helper"

class Seller::BillingB2cHandoversControllerTest < ActionDispatch::IntegrationTest
  include ProfessionalScenarioHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  def users(name)
    { one: @seed_seller, two: @seed_buyer }.fetch(name)
  end

  setup do
    @previous_billing = Rails.configuration.x.billing_enabled
    Rails.configuration.x.billing_enabled = true
    @seed_seller = User.create!(email_address: "handover-owner-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    @seed_buyer = User.create!(email_address: "handover-buyer-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    build_professional_scenario
    Current.session = @buyer_session
    @order = ActsAsTenant.with_tenant(@shop) do
      preview = OrderSubmission.prepare!(actor: @buyer, cart_id: @cart.id, slot_id: @slot.id)
      order = OrderSubmission.call(actor: @buyer, accepted_token: preview.fetch(:token))
      Current.session = @seller_session
      OrderWorkflow.call(order_id: order.id, actor: @seller, action: "accept", idempotency_key: SecureRandom.uuid,
        final_fulfillment: order.summary.slice("point", "slot_id", "slot"), final_fulfillment_at: @slot.starts_at.iso8601(6))
      %w[prepare mark_ready].each do |action|
        OrderWorkflow.call(order_id: order.id, actor: @seller, action:, idempotency_key: SecureRandom.uuid)
      end
      order.reload
    end
    sign_in_as(@seller)
    Current.session.update!(selected_shop_id: @shop.id, shop_context_version: 1)
  end

  teardown do
    Rails.configuration.x.billing_enabled = @previous_billing
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "seller declares actual quantities and may withdraw without another handover" do
    get seller_order_path(@order)
    assert_response :success
    assert_includes response.body, I18n.t("invoicing.b2c_handover.attested")
    assert_includes response.body, I18n.t("invoicing.b2c_handover.quantity")
    key = SecureRandom.uuid
    post seller_order_b2c_handover_path(@order), params: handover_params(key:)
    assert_redirected_to seller_order_path(@order)
    events = ActsAsTenant.with_tenant(@shop) { BillingB2cHandoverEvent.order(:id).to_a }
    assert_equal [ "record" ], events.map(&:action)
    assert_equal @seller.id, events.first.actor_id

    delete seller_order_b2c_handover_path(@order), params: {
      shop_context_version: 1,
      billing_b2c_handover: { request_key: SecureRandom.uuid, event_id: events.first.id, attested: "1" }
    }
    assert_redirected_to seller_order_path(@order)
    events = ActsAsTenant.with_tenant(@shop) { BillingB2cHandoverEvent.order(:id).to_a }
    assert_equal %w[record invalidate], events.map(&:action)
    assert_empty events.last.items
    assert_equal events.first.id, events.last.original_event_id
  end

  test "seller may declare a partial quantity but cannot submit without attesting" do
    post seller_order_b2c_handover_path(@order), params: handover_params(quantity: "1")
    assert_redirected_to seller_order_path(@order)
    event = ActsAsTenant.with_tenant(@shop) { BillingB2cHandoverEvent.sole }
    assert_equal "1.0", event.items.sole.fetch("quantity")
    post seller_order_b2c_handover_path(@order), params: handover_params(attested: "0")
    assert_response :bad_request
    assert_equal 1, ActsAsTenant.with_tenant(@shop) { BillingB2cHandoverEvent.count }
  end

  test "seller corrects a withdrawn attestation without replacing its history" do
    post seller_order_b2c_handover_path(@order), params: handover_params
    first = ActsAsTenant.with_tenant(@shop) { BillingB2cHandoverEvent.order(:id).last }
    delete seller_order_b2c_handover_path(@order), params: {
      shop_context_version: 1,
      billing_b2c_handover: { request_key: SecureRandom.uuid, event_id: first.id, attested: "1" }
    }
    withdrawal = ActsAsTenant.with_tenant(@shop) { BillingB2cHandoverEvent.order(:id).last }
    get seller_order_path(@order)
    assert_response :success
    assert_includes response.body, I18n.t("invoicing.b2c_handover.correction_attested")
    values = handover_params
    values[:billing_b2c_handover].merge!(event_id: withdrawal.id, reason: "attestation_error")
    patch seller_order_b2c_handover_path(@order), params: values
    assert_redirected_to seller_order_path(@order)
    assert_equal I18n.t("invoicing.b2c_handover.corrected"), flash[:notice]
    events = ActsAsTenant.with_tenant(@shop) { BillingB2cHandoverEvent.order(:id).to_a }
    assert_equal %w[record invalidate amend], events.map(&:action)
    assert_equal withdrawal.id, events.last.original_event_id
    assert_equal @seller.id, events.last.actor_id
    get seller_order_path(@order)
    assert_response :success
    assert_includes response.body, I18n.t("invoicing.b2c_handover.withdraw_attested")
  end

  test "a seller in another shop cannot declare a handover" do
    other = User.create!(email_address: "handover-other-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: other, status: "accepted")
    shop = Shop.create!(user: other, seller_application: application, name: "Other synthetic shop")
    sign_in_as(other)
    Current.session.update!(selected_shop_id: shop.id, shop_context_version: 1)

    post seller_order_b2c_handover_path(@order), params: handover_params
    assert_response :not_found
    patch seller_order_b2c_handover_path(@order), params: handover_params
    assert_response :not_found
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { BillingB2cHandoverEvent.count }
  end

  test "disabled guard leaves the ordinary order page available and blocks the handover route" do
    ENV["BILLING_B2C_HANDOVER_TEST"] = "0"
    get seller_order_path(@order)
    assert_response :success
    assert_not_includes response.body, I18n.t("invoicing.b2c_handover.title")
    post seller_order_b2c_handover_path(@order), params: handover_params
    assert_response :not_found
    patch seller_order_b2c_handover_path(@order), params: handover_params
    assert_response :not_found
  ensure
    ENV["BILLING_B2C_HANDOVER_TEST"] = "1"
  end

  private
    def handover_params(key: SecureRandom.uuid, quantity: "2", attested: "1")
      item_id = ActsAsTenant.with_tenant(@shop) { @order.order_items.sole.id }
      { shop_context_version: 1, billing_b2c_handover: {
        request_key: key, attested:, items: [ { order_item_id: item_id, quantity: } ]
      } }
    end
end
