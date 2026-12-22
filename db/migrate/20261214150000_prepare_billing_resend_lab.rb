class PrepareBillingResendLab < ActiveRecord::Migration[8.1]
  def change
    add_reference :billing_email_deliveries, :request_session, foreign_key: { to_table: :sessions, on_delete: :nullify }
    add_column :billing_email_deliveries, :shop_context_version, :bigint
    add_column :billing_email_deliveries, :recipient_confirmed_at, :datetime
    add_column :billing_email_deliveries, :correlation_id, :uuid
    add_column :billing_email_deliveries, :resend_email_id, :string, limit: 255
    add_index :billing_email_deliveries, :correlation_id, unique: true
    add_index :billing_email_deliveries, :resend_email_id, unique: true
    add_index :billing_email_deliveries, [ :id, :shop_id ], unique: true
    add_check_constraint :billing_email_deliveries,
      "(correlation_id IS NULL AND request_session_id IS NULL AND shop_context_version IS NULL AND " \
        "recipient_confirmed_at IS NULL AND resend_email_id IS NULL) OR " \
        "(correlation_id IS NOT NULL AND shop_context_version IS NOT NULL AND recipient_confirmed_at IS NOT NULL)",
      name: "billing_email_resend_identity"

    create_table :billing_email_delivery_events do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :billing_email_delivery_id, null: false
      t.string :provider_event_id, null: false, limit: 255
      t.string :provider_email_id, null: false, limit: 255
      t.string :event_type, null: false, limit: 30
      t.string :payload_digest, null: false, limit: 64
      t.datetime :occurred_at, null: false
      t.timestamps
    end
    add_index :billing_email_delivery_events, :provider_event_id, unique: true
    add_index :billing_email_delivery_events, [ :billing_email_delivery_id, :shop_id ], name: "index_billing_email_events_delivery"
    add_foreign_key :billing_email_delivery_events, :billing_email_deliveries,
      column: [ :billing_email_delivery_id, :shop_id ], primary_key: [ :id, :shop_id ],
      name: "fk_billing_email_event_delivery"
    add_check_constraint :billing_email_delivery_events, "payload_digest ~ '^[0-9a-f]{64}$'",
      name: "billing_email_events_payload_digest"
    add_check_constraint :billing_email_delivery_events,
      "event_type IN ('email.sent', 'email.delivered', 'email.opened', 'email.bounced', 'email.failed')",
      name: "billing_email_events_type"
  end
end
