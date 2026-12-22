require "test_helper"

class BillingFeatureTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  self.fixture_table_names = []

  setup { @previous_flag = Rails.configuration.x.billing_enabled }
  teardown { Rails.configuration.x.billing_enabled = @previous_flag }

  test "billing is off by default and cannot be enabled outside test" do
    assert_equal false, @previous_flag
    assert_not BillingFeature.enabled?

    Rails.configuration.x.billing_enabled = true
    assert BillingFeature.enabled?
    previous_env = Rails.env
    Rails.env = "production"
    assert_not BillingFeature.enabled?
  ensure
    Rails.env = previous_env if previous_env
  end

  test "a missing billing schema is tolerated only while billing is disabled" do
    singleton = BillingDocumentDelivery.singleton_class
    own_method = singleton.instance_methods(false).include?(:table_exists?)
    original = singleton.instance_method(:table_exists?) if own_method
    singleton.define_method(:table_exists?) { false }
    Rails.configuration.x.billing_enabled = false
    scope = Object.new
    assert_same scope, BilledDeliveryNotes.exclude(scope, shop_id: 1)

    Rails.configuration.x.billing_enabled = true
    assert_raises(BilledDeliveryNotes::SchemaUnavailable) do
      BilledDeliveryNotes.exclude(scope, shop_id: 1)
    end
  ensure
    singleton.remove_method(:table_exists?)
    singleton.define_method(:table_exists?, original) if own_method
  end
end
