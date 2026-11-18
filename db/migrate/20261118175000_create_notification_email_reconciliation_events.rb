class CreateNotificationEmailReconciliationEvents < ActiveRecord::Migration[8.1]
  def change
    change_check_constraint :message_notifications,
      "status IN ('pending', 'sending', 'sent', 'failed', 'suppressed', 'unknown') AND attempts >= 0",
      name: "message_notifications_status_check"
    create_table :notification_email_reconciliation_events do |t|
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.references :shop, foreign_key: { on_delete: :nullify }
      t.references :message_notification, foreign_key: { on_delete: :nullify }
      t.references :moderation_notice, foreign_key: { on_delete: :nullify }
      t.references :service_notification_event, foreign_key: { on_delete: :nullify }
      t.string :source_kind, null: false
      t.bigint :source_id, null: false
      t.integer :attempt, null: false
      t.string :action, null: false
      t.string :previous_status, null: false
      t.string :resulting_status, null: false
      t.string :reason, limit: 500, null: false
      t.timestamps
      t.index %i[source_kind source_id attempt], unique: true, name: "index_notification_email_reconciliations_on_attempt"
    end
  end

  private
    def change_check_constraint(table, expression, name:)
      remove_check_constraint table, name:,
        expression: "status IN ('pending', 'sent', 'failed', 'suppressed', 'unknown') AND attempts >= 0"
      add_check_constraint table, expression, name:
    end
end
