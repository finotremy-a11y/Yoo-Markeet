class TrackOrderAndGroupEmailOutcomes < ActiveRecord::Migration[8.1]
  TABLES = %i[order_notifications group_notifications].freeze

  def change
    TABLES.each do |table|
      add_column table, :email_status, :string, null: false, default: "pending"
      add_column table, :email_attempted_at, :datetime
      add_index table, %i[email_status id]
      add_check_constraint table, "email_status IN ('pending', 'sending', 'sent', 'failed', 'suppressed', 'unknown')",
        name: "#{table}_email_status_check"
      reversible do |dir|
        dir.up do
          execute <<~SQL
            UPDATE #{table}
            SET email_status = CASE
              WHEN email_delivered_at IS NOT NULL THEN 'sent'
              WHEN email_suppressed_at IS NOT NULL THEN 'suppressed'
              WHEN email_attempts > 0 THEN 'unknown'
              ELSE 'pending'
            END
          SQL
        end
      end
    end
    add_reference :notification_email_reconciliation_events, :order_notification, foreign_key: { on_delete: :nullify }
    add_reference :notification_email_reconciliation_events, :group_notification, foreign_key: { on_delete: :nullify }

    remove_check_constraint :communication_recipients, name: "communication_recipients_delivery_check",
      expression: communication_check(%w[pending sent failed suppressed unknown])
    add_check_constraint :communication_recipients, communication_check(%w[pending sending sent failed suppressed unknown]),
      name: "communication_recipients_delivery_check"
  end

  private
    def communication_check(statuses)
      list = statuses.map { |status| connection.quote(status) }.join(", ")
      "channel IN ('app', 'email') AND status IN (#{list}) AND confirmed_revision > 0 AND attempts >= 0 " \
        "AND (status = 'sent') = (delivered_at IS NOT NULL) AND (status = 'suppressed') = (suppression_reason IS NOT NULL)"
    end
end
