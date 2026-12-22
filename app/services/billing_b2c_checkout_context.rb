require Rails.root.join("lib/billing_isolated_schema_guard")

class BillingB2cCheckoutContext
  FLAG = "BILLING_B2C_CHECKOUT_TEST"
  VALUES = {
    "customer_kind" => %w[consumer professional unknown],
    "sale_country" => %w[france other unknown],
    "invoice_request" => %w[requested not_requested unknown],
    "delivery_destination" => %w[home other not_applicable unknown]
  }.freeze
  REQUIRED_FIELDS = %w[customer_kind sale_country invoice_request].freeze

  def self.available?
    return false unless Rails.env.test? && ENV["BILLING_ISOLATED_TEST"] == "1" &&
      ENV[FLAG] == "1" && BillingFeature.enabled?

    BillingIsolatedSchemaGuard.verify!
    true
  rescue BillingIsolatedSchemaGuard::Unavailable
    Rails.logger.warn("B2C checkout test unavailable: isolated database guard rejected")
    false
  end

  def self.normalize!(context)
    return nil if context.nil?

    raise OrderSubmission::InvalidConfirmation unless available? && context.is_a?(Hash) &&
      (REQUIRED_FIELDS - context.keys).empty? && (context.keys - VALUES.keys).empty? &&
      context.all? { |key, value| VALUES.fetch(key).include?(value) }

    context.slice(*VALUES.keys)
  end
end
