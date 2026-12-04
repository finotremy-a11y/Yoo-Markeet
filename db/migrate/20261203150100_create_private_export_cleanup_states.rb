class CreatePrivateExportCleanupStates < ActiveRecord::Migration[8.1]
  def change
    create_table :private_export_cleanup_states do |t|
      t.string :domain, null: false
      t.datetime :monitoring_started_at, null: false
      t.datetime :last_started_at
      t.datetime :last_finished_at
      t.datetime :last_success_at
      t.bigint :cursor_id, default: 0, null: false
      t.integer :deleted_count, default: 0, null: false
      t.integer :failed_count, default: 0, null: false
      t.bigint :retry_runs, default: 0, null: false
      t.bigint :duration_ms, default: 0, null: false
      t.bigint :pending_count, default: 0, null: false
      t.datetime :oldest_due_at
      t.timestamps
    end
    add_index :private_export_cleanup_states, :domain, unique: true
    add_check_constraint :private_export_cleanup_states, "domain IN ('orders', 'professional_customers')",
      name: "private_export_cleanup_states_domain_check"
    add_check_constraint :private_export_cleanup_states,
      "cursor_id >= 0 AND deleted_count >= 0 AND failed_count >= 0 AND retry_runs >= 0 AND duration_ms >= 0 AND pending_count >= 0",
      name: "private_export_cleanup_states_counts_check"
  end
end
