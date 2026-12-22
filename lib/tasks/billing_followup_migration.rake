require Rails.root.join("lib/billing_followup_migration_guard")

namespace :billing_followup do
  task migration_preflight: :environment do
    paths = ActiveRecord::Tasks::DatabaseTasks.migrations_paths.dup
    ActiveRecord::Base.configurations.configs_for(env_name: Rails.env).each do |config|
      paths.concat(Array(config.migrations_paths))
    end
    selected = paths.any? do |path|
      Dir.glob(Rails.root.join(path, "20261217170000_create_billing_b2c_followups.rb")).any?
    end
    BillingFollowupMigrationGuard.verify! if selected
  end
end

Rake::Task.tasks.each do |task|
  next unless task.name == "db:prepare" || task.name == "db:rollback" ||
    task.name == "db:forward" || task.name == "db:migrate" || task.name.start_with?("db:migrate:")

  task.prerequisites.unshift("billing_followup:migration_preflight")
end
