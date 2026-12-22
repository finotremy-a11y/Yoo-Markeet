unless ENV["RAILS_ENV"] == "test" && ENV["BILLING_ISOLATED_TEST"] == "1" &&
    ENV["BILLING_B2C_FOLLOWUP_GUARD_TEST"] == "1"
  raise "B2C follow-up guard tests require the explicit disposable isolated runner"
end
require_relative "../../config/environment"
require_relative "../../lib/billing_isolated_schema_guard"
BillingIsolatedSchemaGuard.verify!
require "test_helper"

class BillingB2cFollowupGuardTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  self.fixture_table_names = []
  parallelize(workers: 1)

  class AdminConnection < ActiveRecord::Base
    self.abstract_class = true
  end

  setup do
    @previous_enabled = Rails.configuration.x.billing_enabled
    Rails.configuration.x.billing_enabled = true
    AdminConnection.establish_connection(ENV.fetch("FOLLOWUP_ADMIN_URL"))
    assert_equal "isolated_billing_test", AdminConnection.connection.select_value("SELECT current_database()")
    assert_equal "billing_app", ActiveRecord::Base.connection.select_value("SELECT current_user")
  end

  teardown do
    AdminConnection.connection_pool.disconnect!
    Rails.configuration.x.billing_enabled = @previous_enabled
  end

  test "accepts only the opted in restricted connection" do
    assert BillingB2cFollowupGuard.verify!
    previous = ENV["BILLING_B2C_FOLLOWUP_TEST"]
    ENV["BILLING_B2C_FOLLOWUP_TEST"] = "0"
    assert_raises(BillingB2cFollowupGuard::Unavailable) { BillingB2cFollowupGuard.verify! }
  ensure
    ENV["BILLING_B2C_FOLLOWUP_TEST"] = previous
  end

  test "rejects a disabled or missing append-only trigger" do
    table = "billing_b2c_followups"
    trigger = "#{table}_immutable"
    admin = AdminConnection.connection
    admin.execute("ALTER TABLE public.#{table} DISABLE TRIGGER #{trigger}")
    assert_raises(BillingB2cFollowupGuard::Unavailable) { BillingB2cFollowupGuard.verify! }
  ensure
    admin&.execute("ALTER TABLE public.#{table} ENABLE ALWAYS TRIGGER #{trigger}")
  end

  test "rejects a modified timestamp function" do
    admin = AdminConnection.connection
    admin.execute(<<~SQL)
      CREATE OR REPLACE FUNCTION public.set_b2c_followup_created_at() RETURNS trigger
      LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $function$
      BEGIN RETURN NEW; END;
      $function$
    SQL
    assert_raises(BillingB2cFollowupGuard::Unavailable) { BillingB2cFollowupGuard.verify! }
  ensure
    admin&.execute(<<~SQL)
      CREATE OR REPLACE FUNCTION public.set_b2c_followup_created_at() RETURNS trigger
      LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $function$
      BEGIN
        NEW.created_at := clock_timestamp();
        RETURN NEW;
      END;
      $function$
    SQL
  end

  test "rejects an additional trigger" do
    admin = AdminConnection.connection
    admin.execute(<<~SQL)
      CREATE TRIGGER followup_unexpected BEFORE DELETE ON public.billing_b2c_followups
      FOR EACH ROW EXECUTE FUNCTION public.prevent_billing_record_mutation()
    SQL
    assert_raises(BillingB2cFollowupGuard::Unavailable) { BillingB2cFollowupGuard.verify! }
  ensure
    admin&.execute("DROP TRIGGER IF EXISTS followup_unexpected ON public.billing_b2c_followups")
  end

  test "rejects column and sequence mutation privileges" do
    admin = AdminConnection.connection
    admin.execute("GRANT UPDATE (created_at) ON public.billing_b2c_followups TO billing_app")
    assert_raises(BillingB2cFollowupGuard::Unavailable) { BillingB2cFollowupGuard.verify! }
    admin.execute("REVOKE UPDATE (created_at) ON public.billing_b2c_followups FROM billing_app")
    admin.execute("GRANT UPDATE ON SEQUENCE public.billing_b2c_followups_id_seq TO billing_app")
    assert_raises(BillingB2cFollowupGuard::Unavailable) { BillingB2cFollowupGuard.verify! }
  ensure
    admin&.execute("REVOKE UPDATE (created_at) ON public.billing_b2c_followups FROM billing_app")
    admin&.execute("REVOKE UPDATE ON SEQUENCE public.billing_b2c_followups_id_seq FROM billing_app")
  end
end
