class DeriveModerationContextFromSources < ActiveRecord::Migration[8.1]
  def up
    execute "DROP TRIGGER IF EXISTS communication_moderation_events_context ON communication_moderation_events"
    execute "DROP TRIGGER IF EXISTS message_reports_context ON message_reports"
    execute "DROP FUNCTION IF EXISTS check_communication_moderation_context()"
    # Mixed platform/tenant envelopes inherit context from their immutable, foreign-keyed source.
    # No duplicated nullable tenant column or schema-load-dependent trigger is necessary.
    remove_reference :message_reports, :shop, foreign_key: true
    remove_check_constraint :communication_moderation_events, name: "communication_moderation_events_target_check"
    remove_reference :communication_moderation_events, :shop, foreign_key: true
    add_check_constraint :communication_moderation_events,
      "(anonymized_at IS NOT NULL AND actor_id IS NULL AND subject_user_id IS NULL AND group_id IS NULL AND message_id IS NULL AND message_report_id IS NULL) OR " \
      "(anonymized_at IS NULL AND actor_id IS NOT NULL AND num_nonnulls(subject_user_id, group_id, message_id, message_report_id) = 1)",
      name: "communication_moderation_events_target_check"
    remove_check_constraint :communication_moderation_events, name: "communication_moderation_events_action_check"
    add_check_constraint :communication_moderation_events,
      "action IN ('hide_message', 'suspend_account', 'reactivate_account', 'suspend_group', 'reactivate_group', 'dismiss_report', 'resolve_report', 'uphold_review', 'grant_review')",
      name: "communication_moderation_events_action_check"
  end

  def down
    raise ActiveRecord::IrreversibleMigration, "Moderation context is derived from its source"
  end
end
