module BillingIsolatedSchemaGuard
  class Unavailable < RuntimeError; end

  def self.verify!
    raise Unavailable, "Billing test schema requires an isolated test database" unless
      Rails.env.test? && ENV["BILLING_ISOLATED_TEST"] == "1"

    isolated = ActiveRecord::Base.connection.select_value(<<~SQL)
      SELECT current_database() = 'isolated_billing_test'
        AND pg_catalog.current_setting('listen_addresses') = ''
        AND pg_catalog.inet_server_addr() IS NULL
    SQL
    raise Unavailable, "Billing test schema requires an isolated test database" unless isolated == true
  end
end
