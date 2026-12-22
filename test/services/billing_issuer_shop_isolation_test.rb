require_relative "../../config/environment"
require "minitest/autorun"
require "pg"
require_relative "../../lib/billing_isolated_schema_guard"
require_relative "../../db/migrate/20261221204500_bind_billing_issuer_to_owner_shop"

class BillingIssuerShopIsolationTest < Minitest::Test
  def test_owner_constraint_rejects_existing_and_new_cross_shop_assignments
    skip "Requires the dedicated issuer isolation test runner" unless ENV["BILLING_ISSUER_ISOLATION_TEST"] == "1"

    BillingIsolatedSchemaGuard.verify!
    connection = ActiveRecord::Base.connection
    identity = connection.select_one(<<~SQL)
      SELECT current_user AS role_name, current_setting('data_directory') AS data_directory,
        shobj_description(oid, 'pg_database') AS marker
      FROM pg_database WHERE datname = current_database()
    SQL
    assert_equal "lab", identity.fetch("role_name")
    assert_equal ENV.fetch("BILLING_ISSUER_TEST_DATA"), identity.fetch("data_directory")
    assert_equal ENV.fetch("BILLING_ISSUER_TEST_MARKER"), identity.fetch("marker")
    assert_equal 0, connection.select_value("SELECT count(*) FROM shops").to_i
    assert_equal 0, connection.select_value("SELECT count(*) FROM billing_issuers").to_i
    assert_equal 0, connection.select_value("SELECT count(*) FROM billing_issuer_shops").to_i

    migration = BindBillingIssuerToOwnerShop.new
    refute connection.foreign_key_exists?(:billing_issuer_shops, name: "fk_billing_issuer_shop_owner")

    shop_ids = 2.times.map do |index|
      user_id = connection.select_value(<<~SQL)
        INSERT INTO users (email_address, password_digest, created_at, updated_at)
        VALUES ('issuer-test-#{index}@example.test', 'synthetic', CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
        RETURNING id
      SQL
      application_id = connection.select_value(<<~SQL)
        INSERT INTO seller_applications (user_id, created_at, updated_at)
        VALUES (#{user_id}, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP) RETURNING id
      SQL
      connection.select_value(<<~SQL)
        INSERT INTO shops (user_id, seller_application_id, name, created_at, updated_at)
        VALUES (#{user_id}, #{application_id}, 'Synthetic shop', CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
        RETURNING id
      SQL
    end
    issuer_ids = shop_ids.map.with_index do |shop_id, index|
      legal_reference = index.zero? ? "synthetic-gaec" : "synthetic-other"
      connection.select_value(<<~SQL)
        INSERT INTO billing_issuers (shop_id, legal_reference, legal_identity, created_at, updated_at)
        VALUES (#{shop_id}, '#{legal_reference}', '{"name":"Synthetic"}', CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
        RETURNING id
      SQL
    end
    insert_assignment(connection, shop_ids.first, issuer_ids.first)
    insert_assignment(connection, shop_ids.last, issuer_ids.first)

    assert_raises(ActiveRecord::InvalidForeignKey) { migration.migrate(:up) }
    refute connection.foreign_key_exists?(:billing_issuer_shops, name: "fk_billing_issuer_shop_owner")
    assert_equal 2, connection.select_value("SELECT count(*) FROM billing_issuer_shops").to_i

    connection.execute("DELETE FROM billing_issuer_shops WHERE shop_id = #{shop_ids.last}")
    migration.migrate(:up)
    assert connection.foreign_key_exists?(:billing_issuer_shops, name: "fk_billing_issuer_shop_owner")
    assert connection.select_value(<<~SQL)
      SELECT convalidated AND conenforced FROM pg_constraint
      WHERE conrelid = 'public.billing_issuer_shops'::regclass
        AND conname = 'fk_billing_issuer_shop_owner'
    SQL

    app = PG.connect(host: ENV.fetch("PGHOST"), port: ENV.fetch("PGPORT"),
      dbname: "isolated_billing_test", user: "billing_app")
    assert_equal "billing_app", app.exec("SELECT current_user").first.fetch("current_user")
    assert_equal 1, app.exec(<<~SQL).ntuples
      SELECT 1 FROM billing_issuer_shops s
      JOIN billing_issuers i ON i.id = s.billing_issuer_id AND i.shop_id = s.shop_id
      WHERE i.legal_reference = 'synthetic-gaec'
    SQL
    assert_equal "f", app.exec(<<~SQL).first.fetch("privileged")
      SELECT rolsuper OR rolcreatedb OR rolcreaterole OR rolbypassrls AS privileged
      FROM pg_roles WHERE rolname = current_user
    SQL
    error = assert_raises(PG::ForeignKeyViolation) do
      app.exec(<<~SQL)
        INSERT INTO billing_issuer_shops (shop_id, billing_issuer_id, created_at, updated_at)
        VALUES (#{shop_ids.last}, #{issuer_ids.first}, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
      SQL
    end
    assert_equal "fk_billing_issuer_shop_owner", error.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME)
    app.exec(<<~SQL)
      INSERT INTO billing_issuer_shops (shop_id, billing_issuer_id, created_at, updated_at)
      VALUES (#{shop_ids.last}, #{issuer_ids.last}, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
    SQL
    error = assert_raises(PG::ForeignKeyViolation) do
      app.exec("UPDATE billing_issuer_shops SET billing_issuer_id = #{issuer_ids.first} WHERE shop_id = #{shop_ids.last}")
    end
    assert_equal "fk_billing_issuer_shop_owner", error.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME)
    assert_equal [ "1", "1" ], app.exec("SELECT next_number FROM billing_issuers ORDER BY id").map { |row| row.fetch("next_number") }
    migration.migrate(:down)
    refute connection.foreign_key_exists?(:billing_issuer_shops, name: "fk_billing_issuer_shop_owner")
    migration.migrate(:up)
    assert connection.foreign_key_exists?(:billing_issuer_shops, name: "fk_billing_issuer_shop_owner")
  ensure
    app&.close
  end

  private
    def insert_assignment(connection, shop_id, issuer_id)
      connection.execute(<<~SQL)
        INSERT INTO billing_issuer_shops (shop_id, billing_issuer_id, created_at, updated_at)
        VALUES (#{shop_id}, #{issuer_id}, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
      SQL
    end
end
