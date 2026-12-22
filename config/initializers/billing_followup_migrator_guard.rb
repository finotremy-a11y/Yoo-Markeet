require Rails.root.join("lib/billing_followup_migration_guard")
require "active_record/migration"

module BillingFollowupMigratorGuard
  def initialize(direction, migrations, schema_migration, internal_metadata, target_version = nil)
    if migrations.any? { |migration| migration.version == 20261217170000 }
      pool = schema_migration.instance_variable_get(:@pool)
      raise BillingFollowupMigrationGuard::Unavailable, "B2C follow-up migrator pool unavailable" unless pool

      BillingFollowupMigrationGuard.verify!(pool:)
    end
    super
  end
end

ActiveRecord::Migrator.prepend(BillingFollowupMigratorGuard)
