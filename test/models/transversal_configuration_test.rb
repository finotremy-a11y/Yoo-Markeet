require "test_helper"

class TransversalConfigurationTest < ActiveSupport::TestCase
  test "the tenant gem fails closed for tenant-scoped models without a tenant" do
    assert_equal true, ActsAsTenant.configuration.require_tenant
  end

  test "the shared pagination defaults are bounded" do
    assert_equal 20, Pagy::OPTIONS[:limit]
    assert_equal 100, Pagy::OPTIONS[:client_limit]
  end

  test "French is the default interface locale" do
    assert_equal :fr, Rails.application.config.i18n.default_locale
  end
end
