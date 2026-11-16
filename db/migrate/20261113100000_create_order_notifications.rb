class CreateOrderNotifications < ActiveRecord::Migration[8.1]
  def change
    add_index :order_events, [ :id, :shop_id, :order_id ], unique: true, name: "index_order_events_on_identity"
    add_index :orders, [ :created_at, :id ], where: "status = 'submitted'", name: "index_submitted_orders_for_reminders"
    add_index :order_cancellation_requests, [ :created_at, :id ], where: "status = 'pending'",
      name: "index_pending_cancellations_for_reminders"

    create_table :order_notifications do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :order, null: false
      t.references :order_event, null: false
      t.references :recipient, null: false, foreign_key: { to_table: :users }
      t.string :kind, null: false
      t.datetime :email_delivered_at
      t.datetime :email_suppressed_at
      t.datetime :next_email_attempt_at
      t.integer :email_attempts, null: false, default: 0
      t.string :last_email_error
      t.timestamps
    end
    add_index :order_notifications, [ :order_event_id, :recipient_id, :kind ], unique: true,
      name: "index_order_notifications_on_event_recipient_kind"
    add_index :order_notifications, [ :recipient_id, :created_at ]
    add_index :order_notifications, [ :next_email_attempt_at, :id ],
      where: "email_delivered_at IS NULL AND email_suppressed_at IS NULL", name: "index_order_notifications_pending_email"
    add_foreign_key :order_notifications, :orders, column: [ :order_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_foreign_key :order_notifications, :order_events,
      column: [ :order_event_id, :shop_id, :order_id ], primary_key: [ :id, :shop_id, :order_id ],
      on_delete: :cascade, name: "fk_order_notifications_event_identity"
    add_check_constraint :order_notifications,
      "email_attempts >= 0 AND NOT (email_delivered_at IS NOT NULL AND email_suppressed_at IS NOT NULL)",
      name: "order_notifications_delivery_check"
  end
end
