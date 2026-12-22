unless ENV["RAILS_ENV"] == "test" && ENV["BILLING_ISOLATED_TEST"] == "1"
  raise "B2C confirmation tests require the explicit disposable isolated runner"
end
require_relative "../../config/environment"
require_relative "../../lib/billing_isolated_schema_guard"
BillingIsolatedSchemaGuard.verify!
require "test_helper"
require "test_helpers/professional_scenario_helper"

class BillingB2cOrderConfirmationTest < ActionDispatch::IntegrationTest
  include ProfessionalScenarioHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  def users(name)
    { one: @seed_seller, two: @seed_buyer }.fetch(name)
  end

  setup do
    @previous_flag = ENV[BillingB2cCheckoutContext::FLAG]
    @previous_billing = Rails.configuration.x.billing_enabled
    ENV[BillingB2cCheckoutContext::FLAG] = "1"
    Rails.configuration.x.billing_enabled = true
    @seed_seller = User.create!(email_address: "doc-seller-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    @seed_buyer = User.create!(email_address: "doc-buyer-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    build_professional_scenario
    Current.session = @buyer_session
    @order = ActsAsTenant.with_tenant(@shop) do
      preview = OrderSubmission.prepare!(actor: @buyer, cart_id: @cart.id, slot_id: @slot.id,
        b2c_context: { "customer_kind" => "consumer", "sale_country" => "france", "invoice_request" => "requested" })
      OrderSubmission.call(actor: @buyer, accepted_token: preview.fetch(:token))
    end
  end

  teardown do
    ENV[BillingB2cCheckoutContext::FLAG] = @previous_flag
    Rails.configuration.x.billing_enabled = @previous_billing
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "buyer and authorized seller receive the same archived marked confirmation" do
    file = ActsAsTenant.with_tenant(@shop) { BillingB2cOrderConfirmation.find_by!(order: @order) }
    sign_in_as(@buyer)
    get order_b2c_confirmation_path(@order)
    assert_response :success
    assert_equal file.content, response.body
    assert_includes response.headers["Content-Disposition"], "commande-TEST-"
    assert_includes response.headers["Cache-Control"], "no-store"
    get order_path(@order)
    assert_response :success
    assert_includes response.body, I18n.t("invoicing.b2c_confirmation_link")

    sign_in_as(@seller)
    get seller_order_b2c_confirmation_path(@order)
    assert_response :success
    assert_equal file.content, response.body
    get seller_order_path(@order)
    assert_response :success
    assert_includes response.body, I18n.t("invoicing.b2c_confirmation_link")
  end

  test "other buyer and another shop cannot retrieve the confirmation" do
    other = User.create!(email_address: "doc-other-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: other, status: "accepted")
    Shop.create!(user: other, seller_application: application, name: "Synthetic other")
    sign_in_as(other)
    get order_b2c_confirmation_path(@order)
    assert_response :not_found
    get seller_order_b2c_confirmation_path(@order)
    assert_response :not_found
  end

  test "confirmation is unavailable without the isolated checkout guard" do
    sign_in_as(@buyer)
    ENV[BillingB2cCheckoutContext::FLAG] = "0"
    get order_b2c_confirmation_path(@order)
    assert_response :not_found
    get order_path(@order)
    assert_response :success
    assert_not_includes response.body, I18n.t("invoicing.b2c_confirmation_link")
  end
end
