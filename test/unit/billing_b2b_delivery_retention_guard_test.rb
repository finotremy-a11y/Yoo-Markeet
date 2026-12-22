require "minitest/autorun"
require "active_support/all"
require "pathname"

unless defined?(Rails)
  module Rails
    def self.root
      Pathname.new(File.expand_path("../..", __dir__))
    end
  end
end

require_relative "../../app/services/billing_b2b_delivery_proof_workflow"

class BillingB2bDeliveryRetentionGuardTest < Minitest::Test
  def test_proof_creation_refuses_an_unavailable_retention_laboratory
    guard = Class.new
    guard.const_set(:Unavailable, Class.new(StandardError))
    guard.define_singleton_method(:verify_access!) { raise const_get(:Unavailable) }
    BillingB2bDeliveryProofWorkflow.const_set(:BillingB2bSyntheticIssuance, guard)

    assert_raises(guard::Unavailable) do
      BillingB2bDeliveryProofWorkflow.record!(note: nil, actual_at: nil, items: nil, request_key: nil)
    end
  ensure
    BillingB2bDeliveryProofWorkflow.send(:remove_const, :BillingB2bSyntheticIssuance)
  end
end
