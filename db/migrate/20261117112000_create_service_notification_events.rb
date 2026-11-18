class CreateServiceNotificationEvents < ActiveRecord::Migration[8.1]
  def change
    create_table :service_notification_events do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.references :product_inventory, foreign_key: { on_delete: :cascade }
      t.string :kind, null: false
      t.string :event_key, null: false
      t.string :email_status, null: false, default: "not_applicable"
      t.integer :email_attempts, null: false, default: 0
      t.datetime :email_attempted_at
      t.string :last_error_code
      t.timestamps
    end
    add_index :service_notification_events, :event_key, unique: true
    add_index :service_notification_events, [ :email_status, :id ]
    add_check_constraint :service_notification_events,
      "kind IN ('email_verification_requested','email_change_requested','secondary_email_requested','password_reset_requested','password_changed','stock_low')",
      name: "service_notification_events_kind"
    add_check_constraint :service_notification_events,
      "email_status IN ('not_applicable','pending','sending','sent','failed','suppressed','unknown') AND email_attempts >= 0",
      name: "service_notification_events_delivery"
    add_check_constraint :service_notification_events,
      "(kind = 'stock_low' AND product_inventory_id IS NOT NULL AND email_status <> 'not_applicable') OR (kind <> 'stock_low' AND product_inventory_id IS NULL AND email_status = 'not_applicable')",
      name: "service_notification_events_source"
  end
end
