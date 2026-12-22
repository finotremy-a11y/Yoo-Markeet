class CreateAdminSupportRealtimeGrants < ActiveRecord::Migration[8.1]
  def change
    add_column :sessions, :admin_moderation_generation, :bigint, null: false, default: 0

    create_table :admin_support_realtime_grants do |t|
      t.references :session, null: false, foreign_key: { on_delete: :cascade }
      t.references :conversation, null: false, foreign_key: { on_delete: :cascade }
      t.bigint :generation, null: false
      t.datetime :expires_at, null: false
      t.timestamps
    end
    add_index :admin_support_realtime_grants, [ :session_id, :conversation_id ], unique: true,
      name: "index_admin_support_realtime_grants_on_session_and_conversation"
    add_index :admin_support_realtime_grants, :expires_at
  end
end
