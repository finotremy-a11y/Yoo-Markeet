class CreateCommunicationModeration < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :moderation_suspended_at, :datetime
    add_column :sessions, :restricted, :boolean, null: false, default: false
    add_column :groups, :moderation_previous_status, :string
    add_check_constraint :groups, "moderation_previous_status IS NULL OR moderation_previous_status IN ('forming', 'active')",
      name: "groups_moderation_previous_status_check"

    create_table :message_reports do |t|
      t.references :message, null: false, foreign_key: true
      t.references :shop, foreign_key: true
      t.references :reported_by, null: false, foreign_key: { to_table: :users }
      t.string :reason, null: false, limit: 500
      t.string :status, null: false, default: "open"
      t.datetime :closed_at
      t.timestamps
    end
    add_index :message_reports, [ :message_id, :reported_by_id ], unique: true,
      where: "status = 'open'", name: "message_reports_one_open_per_reporter"
    add_index :message_reports, [ :status, :created_at ]
    add_check_constraint :message_reports, "status IN ('open', 'dismissed', 'actioned')", name: "message_reports_status_check"
    add_check_constraint :message_reports, "(status = 'open') = (closed_at IS NULL)", name: "message_reports_closed_check"
    add_check_constraint :message_reports, "length(trim(reason)) > 0", name: "message_reports_reason_check"

    create_table :communication_moderation_events do |t|
      t.references :actor, foreign_key: { to_table: :users }
      t.references :subject_user, foreign_key: { to_table: :users }
      t.references :group, foreign_key: true
      t.references :message, foreign_key: true
      t.references :message_report, foreign_key: true
      t.references :shop, foreign_key: true
      t.references :review_conversation, foreign_key: { to_table: :conversations, on_delete: :nullify }
      t.string :action, null: false
      t.string :reason, null: false, limit: 500
      t.jsonb :changeset, null: false, default: {}
      t.datetime :occurred_at, null: false
      t.datetime :closed_at
      t.datetime :anonymized_at
      t.timestamps
    end
    add_index :communication_moderation_events, [ :closed_at, :anonymized_at ], name: "communication_moderation_events_retention"
    add_index :communication_moderation_events, :review_conversation_id, unique: true,
      where: "review_conversation_id IS NOT NULL", name: "communication_moderation_events_review"
    add_check_constraint :communication_moderation_events,
      "action IN ('hide_message', 'suspend_account', 'reactivate_account', 'suspend_group', 'reactivate_group', 'dismiss_report', 'uphold_review', 'grant_review')",
      name: "communication_moderation_events_action_check"
    add_check_constraint :communication_moderation_events,
      "(anonymized_at IS NOT NULL AND actor_id IS NULL AND subject_user_id IS NULL AND group_id IS NULL AND message_id IS NULL AND message_report_id IS NULL AND shop_id IS NULL) OR " \
      "(anonymized_at IS NULL AND actor_id IS NOT NULL AND num_nonnulls(subject_user_id, group_id, message_id, message_report_id) = 1)",
      name: "communication_moderation_events_target_check"
    add_check_constraint :communication_moderation_events, "length(trim(reason)) > 0", name: "communication_moderation_events_reason_check"
    add_reference :users, :moderation_decision, foreign_key: { to_table: :communication_moderation_events }

    create_table :moderation_review_requests do |t|
      t.references :communication_moderation_event, null: false, foreign_key: true, index: { name: "moderation_reviews_event" }
      t.references :requested_by, null: false, foreign_key: { to_table: :users }
      t.references :conversation, null: false, foreign_key: true
      t.datetime :closed_at
      t.timestamps
    end
    add_index :moderation_review_requests, [ :communication_moderation_event_id, :requested_by_id ],
      unique: true, name: "moderation_reviews_event_requester"
    add_index :moderation_review_requests, :conversation_id, unique: true, name: "moderation_reviews_conversation"

    reversible do |dir|
      dir.up do
        execute <<~SQL
          CREATE FUNCTION check_communication_moderation_context() RETURNS trigger LANGUAGE plpgsql AS $$
          DECLARE expected_shop bigint;
          BEGIN
            IF NEW.message_id IS NOT NULL THEN
              SELECT c.shop_id INTO expected_shop FROM messages m JOIN conversations c ON c.id = m.conversation_id WHERE m.id = NEW.message_id;
            ELSIF TG_TABLE_NAME = 'communication_moderation_events' THEN
              IF NEW.group_id IS NOT NULL THEN
                SELECT shop_id INTO expected_shop FROM groups WHERE id = NEW.group_id;
              ELSIF NEW.message_report_id IS NOT NULL THEN
                SELECT shop_id INTO expected_shop FROM message_reports WHERE id = NEW.message_report_id;
              END IF;
            END IF;
            IF NEW.shop_id IS DISTINCT FROM expected_shop THEN
              RAISE EXCEPTION 'Invalid moderation context' USING ERRCODE = '23514';
            END IF;
            RETURN NEW;
          END;
          $$;
          CREATE TRIGGER message_reports_context BEFORE INSERT OR UPDATE ON message_reports
            FOR EACH ROW EXECUTE FUNCTION check_communication_moderation_context();
          CREATE TRIGGER communication_moderation_events_context BEFORE INSERT OR UPDATE ON communication_moderation_events
            FOR EACH ROW EXECUTE FUNCTION check_communication_moderation_context();
        SQL
      end
      dir.down do
        execute "DROP TRIGGER communication_moderation_events_context ON communication_moderation_events"
        execute "DROP TRIGGER message_reports_context ON message_reports"
        execute "DROP FUNCTION check_communication_moderation_context()"
      end
    end
  end
end
