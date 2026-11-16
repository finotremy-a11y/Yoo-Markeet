class CreateRetentionHoldsAndPurgeLogs < ActiveRecord::Migration[8.1]
  def change
    create_table :retention_holds do |t|
      t.string :record_type, null: false
      t.bigint :record_id, null: false
      t.string :reason, null: false
      t.references :placed_by, null: false, foreign_key: { to_table: :users }
      t.datetime :placed_at, null: false
      t.datetime :released_at
      t.timestamps
    end
    add_index :retention_holds, [ :record_type, :record_id ], where: "released_at IS NULL", name: "index_retention_holds_on_active_record"

    create_table :retention_purge_logs do |t|
      t.string :category, null: false
      t.datetime :ran_at, null: false
      t.integer :purged_count, null: false, default: 0
      t.integer :held_count, null: false, default: 0
      t.timestamps
    end
    add_index :retention_purge_logs, :ran_at
    add_index :retention_purge_logs, [ :category, :ran_at ]
  end
end
