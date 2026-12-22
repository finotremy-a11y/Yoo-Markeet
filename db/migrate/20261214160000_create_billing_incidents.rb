class CreateBillingIncidents < ActiveRecord::Migration[8.1]
  def up
    create_table :billing_incidents do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :billing_email_delivery_id
      t.bigint :billing_issuer_id
      t.string :kind, null: false
      t.datetime :opened_at, null: false
      t.datetime :resolved_at
      t.references :resolved_by, foreign_key: { to_table: :users }
      t.string :resolution_reason, limit: 500
      t.timestamps
    end
    add_index :billing_incidents, [ :id, :shop_id ], unique: true
    add_index :billing_incidents, [ :billing_email_delivery_id, :shop_id ], name: "index_billing_incidents_delivery_fk"
    add_index :billing_incidents, [ :shop_id, :billing_issuer_id ], name: "index_billing_incidents_issuer_fk"
    add_index :billing_incidents, [ :shop_id, :kind, :billing_email_delivery_id ], unique: true,
      where: "resolved_at IS NULL AND billing_email_delivery_id IS NOT NULL", name: "index_billing_incidents_open_delivery"
    add_index :billing_incidents, [ :shop_id, :kind, :billing_issuer_id ], unique: true,
      where: "resolved_at IS NULL AND billing_issuer_id IS NOT NULL", name: "index_billing_incidents_open_issuer"
    add_foreign_key :billing_incidents, :billing_email_deliveries,
      column: [ :billing_email_delivery_id, :shop_id ], primary_key: [ :id, :shop_id ], name: "fk_billing_incidents_delivery"
    add_foreign_key :billing_incidents, :billing_issuer_shops,
      column: [ :shop_id, :billing_issuer_id ], primary_key: [ :shop_id, :billing_issuer_id ], name: "fk_billing_incidents_issuer"
    add_check_constraint :billing_incidents, <<~SQL.squish, name: "billing_incidents_source"
      (kind IN ('eligibility_expired', 'delivery_uncertain', 'job_failed')
        AND billing_email_delivery_id IS NOT NULL AND billing_issuer_id IS NULL) OR
      (kind = 'accounting_closure_unknown' AND billing_issuer_id IS NOT NULL AND billing_email_delivery_id IS NULL)
    SQL
    add_check_constraint :billing_incidents,
      "(resolved_at IS NULL AND resolved_by_id IS NULL AND resolution_reason IS NULL) OR " \
        "(resolved_at IS NOT NULL AND resolution_reason IS NOT NULL AND length(trim(resolution_reason)) > 0)",
      name: "billing_incidents_resolution"

    add_column :service_notification_events, :shop_id, :bigint
    add_column :service_notification_events, :billing_incident_id, :bigint
    add_index :service_notification_events, [ :billing_incident_id, :shop_id ], name: "index_service_events_billing_incident_fk"
    add_index :service_notification_events, [ :billing_incident_id, :user_id ], unique: true,
      where: "billing_incident_id IS NOT NULL", name: "index_service_events_billing_incident_recipient"
    add_foreign_key :service_notification_events, :billing_incidents,
      column: [ :billing_incident_id, :shop_id ], primary_key: [ :id, :shop_id ], name: "fk_service_events_billing_incident"
    remove_check_constraint :service_notification_events, name: "service_notification_events_kind"
    add_check_constraint :service_notification_events,
      "kind IN ('email_verification_requested','email_change_requested','secondary_email_requested'," \
        "'password_reset_requested','password_changed','stock_low','billing_incident')",
      name: "service_notification_events_kind"
    add_check_constraint :service_notification_events,
      "(kind = 'billing_incident' AND billing_incident_id IS NOT NULL AND shop_id IS NOT NULL) OR " \
        "(kind <> 'billing_incident' AND billing_incident_id IS NULL AND shop_id IS NULL)",
      name: "service_notification_events_billing_source"
    remove_check_constraint :personal_notifications, name: "personal_notifications_source_identity"
    add_check_constraint :personal_notifications, personal_source_constraint, name: "personal_notifications_source_identity"
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end

  private
    def personal_source_constraint
      <<~SQL.squish
        (order_notification_id IS NOT NULL AND source_key = 'order_notification:' || order_notification_id::text AND kind IN ('order','delivery','billing')) OR
        (group_notification_id IS NOT NULL AND source_key = 'group_notification:' || group_notification_id::text AND kind = 'group') OR
        (message_notification_id IS NOT NULL AND source_key = 'message_notification:' || message_notification_id::text AND kind IN ('message','attachment_failure')) OR
        (service_notification_event_id IS NOT NULL AND source_key = 'service_notification_event:' || service_notification_event_id::text AND kind IN ('account','security','stock','billing')) OR
        (security_event_id IS NOT NULL AND source_key = 'security_event:' || security_event_id::text AND kind = 'security') OR
        (moderation_event_id IS NOT NULL AND source_key = 'moderation_event:' || moderation_event_id::text AND kind = 'moderation_decision') OR
        (communication_recipient_id IS NOT NULL AND source_key = 'communication_recipient:' || communication_recipient_id::text AND kind = 'communication')
      SQL
    end
end
