class CreateNotificationPreferences < ActiveRecord::Migration[8.1]
  def change
    create_table :notification_preferences do |t|
      t.references :user, null: false, foreign_key: true
      t.string :category, null: false
      t.string :channel, null: false
      t.boolean :enabled, null: false
      t.integer :revision, null: false, default: 0
      t.timestamps
    end
    add_index :notification_preferences, [ :user_id, :category, :channel ], unique: true,
      name: "index_notification_preferences_on_user_category_channel"
    add_index :notification_preferences, [ :id, :user_id ], unique: true
    add_check_constraint :notification_preferences, "revision >= 0", name: "notification_preferences_revision_check"
    add_check_constraint :notification_preferences, <<~SQL.squish, name: "notification_preferences_category_channel_check"
      (category = 'direct_messages' AND channel = 'email') OR
      (category IN ('group_announcements', 'shop_news', 'promotions') AND channel IN ('app', 'email')) OR
      (category = 'urgent_delivery_sms' AND channel = 'sms')
    SQL

    create_table :notification_preference_events do |t|
      t.references :user, null: false, foreign_key: true
      t.references :notification_preference, null: false, foreign_key: true,
        index: { name: "index_notification_preference_events_on_preference" }
      t.bigint :actor_id, null: false
      t.bigint :session_id, null: false
      t.boolean :previous_enabled
      t.boolean :enabled, null: false
      t.integer :revision, null: false
      t.string :origin, null: false
      t.string :consent_text_version, null: false
      t.datetime :occurred_at, null: false
      t.timestamps
    end
    add_foreign_key :notification_preference_events, :users, column: :actor_id
    add_foreign_key :notification_preference_events, :notification_preferences,
      column: [ :notification_preference_id, :user_id ], primary_key: [ :id, :user_id ]
    add_index :notification_preference_events, [ :user_id, :occurred_at, :id ],
      name: "index_notification_preference_events_on_user_and_time"
    add_index :notification_preference_events, [ :notification_preference_id, :revision ], unique: true,
      name: "index_notification_preference_events_on_preference_revision"
    add_check_constraint :notification_preference_events, "revision > 0", name: "notification_preference_events_revision_check"
    add_check_constraint :notification_preference_events, "origin IN ('user', 'legacy_email')",
      name: "notification_preference_events_origin_check"
    add_check_constraint :notification_preference_events, "actor_id = user_id",
      name: "notification_preference_events_actor_check"
  end
end
