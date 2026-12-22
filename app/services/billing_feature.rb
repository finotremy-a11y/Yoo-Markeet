class BillingFeature
  def self.enabled?
    Rails.env.test? && Rails.configuration.x.billing_enabled == true
  end
end
