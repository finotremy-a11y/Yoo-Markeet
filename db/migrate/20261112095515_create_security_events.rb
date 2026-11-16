class CreateSecurityEvents < ActiveRecord::Migration[8.1]
  def change
    create_table :security_events do |t|
      t.string :event_type, null: false
      t.bigint :subject_user_id
      t.string :recorded_by, null: false
      t.datetime :occurred_at, null: false

      t.timestamps
    end
    add_index :security_events, :occurred_at
    add_index :security_events, [ :subject_user_id, :occurred_at ]
  end
end
