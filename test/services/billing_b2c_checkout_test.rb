unless ENV["RAILS_ENV"] == "test" && ENV["BILLING_ISOLATED_TEST"] == "1"
  raise "B2C checkout tests require the explicit disposable isolated runner"
end
require_relative "../../config/environment"
require_relative "../../lib/billing_isolated_schema_guard"
BillingIsolatedSchemaGuard.verify!
require "test_helper"
require "test_helpers/professional_scenario_helper"

class BillingB2cCheckoutTest < ActiveSupport::TestCase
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
    @seed_seller = User.create!(email_address: "checkout-seller-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    @seed_buyer = User.create!(email_address: "checkout-buyer-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    build_professional_scenario
    Current.session = @buyer_session
    @context = { "customer_kind" => "consumer", "sale_country" => "france", "invoice_request" => "requested",
      "delivery_destination" => "not_applicable" }
  end

  teardown do
    ENV[BillingB2cCheckoutContext::FLAG] = @previous_flag
    Rails.configuration.x.billing_enabled = @previous_billing
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "buyer review and signed order retain explicit declarations without recording payment" do
    ActsAsTenant.with_tenant(@shop) do
      before = OrderPaymentRecord.count
      preview = OrderSubmission.prepare!(actor: @buyer, cart_id: @cart.id, slot_id: @slot.id, b2c_context: @context)
      assert_equal @context, preview.fetch(:summary).fetch("b2c_document_context")
      reviewed = OrderSubmission.review!(actor: @buyer, cart_id: @cart.id, slot_id: @slot.id, token: preview.fetch(:token))
      assert_equal @context, reviewed.fetch(:summary).fetch("b2c_document_context")
      order = OrderSubmission.call(actor: @buyer, accepted_token: preview.fetch(:token))
      assert_equal @context, order.summary.fetch("b2c_document_context")
      confirmation = BillingB2cOrderConfirmation.find_by!(order:)
      text = PDF::Reader.new(StringIO.new(confirmation.verified_bytes!)).pages.map(&:text)
      assert_not_empty text
      text.each { |page| assert_includes page, BillingB2cOrderConfirmationWorkflow::MARKER }
      assert_includes text.first, I18n.t("invoicing.b2c_confirmation_not_invoice")
      assert_not_includes confirmation.snapshot.keys, "payment"
      assert_raises(ActiveRecord::RecordNotSaved) { confirmation.update!(snapshot: {}) }
      assert_equal order.id, OrderSubmission.call(actor: @buyer, accepted_token: preview.fetch(:token)).id
      assert_equal before, OrderPaymentRecord.count
      assert_empty order.order_events.where(action: %w[mark_paid correct_payment])
    end
  end

  test "unprovided or unknown declarations do not prevent an order" do
    ActsAsTenant.with_tenant(@shop) do
      context = @context.transform_values { "unknown" }
      preview = OrderSubmission.prepare!(actor: @buyer, cart_id: @cart.id, slot_id: @slot.id, b2c_context: context)
      order = OrderSubmission.call(actor: @buyer, accepted_token: preview.fetch(:token))
      assert_equal context, order.summary.fetch("b2c_document_context")
    end
  end

  test "every page of a long confirmation is marked as a test order rather than an invoice" do
    snapshot = {
      "point" => { "name" => "Synthetic point", "location" => "Synthetic address" },
      "slot" => { "starts_at" => "2026-01-01T10:00:00Z", "ends_at" => "2026-01-01T11:00:00Z" },
      "items" => Array.new(100) { |index| { "name" => "Synthetic product #{index}", "quantity" => "1", "line_total_cents" => 100 } },
      "subtotal_cents" => 10_000, "fee_cents" => 0, "total_cents" => 10_000
    }
    bytes = ActsAsTenant.with_tenant(@shop) do
      BillingB2cOrderConfirmationWorkflow.send(:render, order: Order.new(id: 1), snapshot:)
    end
    pages = PDF::Reader.new(StringIO.new(bytes)).pages
    assert_operator pages.size, :>, 1
    pages.each do |page|
      assert_includes page.text, BillingB2cOrderConfirmationWorkflow::MARKER
      assert_includes page.text, I18n.t("invoicing.b2c_confirmation_not_invoice")
    end
  end

  test "invalid declarations and disabled guard refuse the optional test context" do
    ActsAsTenant.with_tenant(@shop) do
      assert_raises(OrderSubmission::InvalidConfirmation) do
        OrderSubmission.prepare!(actor: @buyer, cart_id: @cart.id, slot_id: @slot.id,
          b2c_context: @context.merge("payment_method" => "cash"))
      end
      ENV[BillingB2cCheckoutContext::FLAG] = "0"
      assert_raises(OrderSubmission::InvalidConfirmation) do
        OrderSubmission.prepare!(actor: @buyer, cart_id: @cart.id, slot_id: @slot.id, b2c_context: @context)
      end
      preview = OrderSubmission.prepare!(actor: @buyer, cart_id: @cart.id, slot_id: @slot.id)
      order = OrderSubmission.call(actor: @buyer, accepted_token: preview.fetch(:token))
      assert_not order.summary.key?("b2c_document_context")
    end
  end
end
