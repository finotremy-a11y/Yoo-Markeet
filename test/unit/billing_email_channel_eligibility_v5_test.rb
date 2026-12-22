require "minitest/autorun"
require "active_support/all"
require_relative "../../app/services/billing_email_channel_eligibility"

class BillingEmailChannelEligibilityV5IdentityTest < Minitest::Test
  def test_v5_requires_a_complete_preserved_customer_identity
    identity = { "name" => "Client", "address" => "1 rue Exemple", "billing_address" => "1 rue Exemple",
      "siren" => "123456789" }

    assert BillingEmailChannelEligibility.send(:customer_identity_sufficient?, identity)
    refute BillingEmailChannelEligibility.send(:customer_identity_sufficient?, nil)
    refute BillingEmailChannelEligibility.send(:customer_identity_sufficient?, identity.except("siren"))
    refute BillingEmailChannelEligibility.send(:customer_identity_sufficient?, identity.merge("siren" => "123"))
    refute BillingEmailChannelEligibility.send(:customer_identity_sufficient?, identity.merge("name" => "\xFF".b.force_encoding("UTF-8")))
  end
end
