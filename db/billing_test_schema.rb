require Rails.root.join("lib/billing_isolated_schema_guard")

BillingIsolatedSchemaGuard.verify!

pool = ActiveRecord::Base.connection_pool
base_version = 20261216130000
barrier_version = 20261217100000
schema_file = Rails.root.join("db/schema.rb")
version_line = File.foreach(schema_file).find { |line| line.start_with?("ActiveRecord::Schema[") }
unless version_line&.match?(/\AActiveRecord::Schema\[8\.1\]\.define\(version: 2026_12_16_130000\) do\s*\z/) &&
    pool.migration_context.migrations.select { |migration| migration.version > base_version && migration.version <= barrier_version }
      .map(&:version) == [ barrier_version ]
  raise "Billing test schema migration versions require review"
end

pool.with_connection do |connection|
  empty = connection.select_value(<<~SQL)
    SELECT NOT EXISTS (
      SELECT 1 FROM pg_catalog.pg_class c
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = 'public'
    ) AND NOT EXISTS (
      SELECT 1 FROM pg_catalog.pg_proc p
      JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'public'
    ) AND NOT EXISTS (
      SELECT 1 FROM pg_catalog.pg_type t
      JOIN pg_catalog.pg_namespace n ON n.oid = t.typnamespace WHERE n.nspname = 'public'
    )
  SQL
  raise "Billing test schema requires an empty public schema" unless empty

  connection.transaction do
    load schema_file
    unless pool.schema_migration.versions.include?(base_version.to_s) &&
        !pool.schema_migration.versions.include?(barrier_version.to_s)
      raise "Billing test schema base migration version is invalid"
    end
    load Rails.root.join("db/migrate/20261217100000_create_billing_delivery_barrier_events.rb")
    CreateBillingDeliveryBarrierEvents.migrate(:up)
    pool.schema_migration.create_version(barrier_version.to_s)
  end
end
