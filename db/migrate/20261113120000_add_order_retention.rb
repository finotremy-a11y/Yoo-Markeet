class AddOrderRetention < ActiveRecord::Migration[8.1]
  def change
    add_column :fulfillment_slots, :anonymized_occupancy_count, :integer, null: false, default: 0
    add_check_constraint :fulfillment_slots, "anonymized_occupancy_count >= 0",
      name: "fulfillment_slots_anonymized_occupancy_nonnegative"
    add_column :orders, :anonymized_at, :datetime
    change_column_null :orders, :user_id, true
    change_column_null :orders, :fulfillment_slot_id, true
    change_column_null :orders, :submission_key, true
    change_column_null :orders, :summary_digest, true
    add_check_constraint :orders, <<~SQL.squish, name: "orders_anonymization_identity_check"
      (anonymized_at IS NULL AND user_id IS NOT NULL AND fulfillment_slot_id IS NOT NULL
        AND submission_key IS NOT NULL AND summary_digest IS NOT NULL)
      OR (anonymized_at IS NOT NULL AND user_id IS NULL AND fulfillment_slot_id IS NULL
        AND submission_key IS NULL AND summary_digest IS NULL)
    SQL
    add_index :orders, [ :status, :id ], where: "anonymized_at IS NULL AND status IN ('delivered', 'cancelled')",
      name: "index_orders_for_retention"
    change_column_null :order_events, :actor_id, true
    change_column_null :order_events, :session_id, true
    change_column_null :order_cancellation_requests, :requested_by_id, true
    change_column_null :order_notifications, :recipient_id, true
    change_column_null :stock_reservations, :actor_id, true
    change_column_null :stock_movements, :actor_id, true
    change_column_null :retention_holds, :placed_by_id, true
    add_check_constraint :retention_holds, "released_at IS NOT NULL OR placed_by_id IS NOT NULL",
      name: "retention_holds_active_actor_required"

    create_table :order_payment_records do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :order_id, null: false
      t.bigint :order_event_id, null: false
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.bigint :session_id, null: false
      t.string :action, null: false
      t.string :from_payment_status, null: false
      t.string :to_payment_status, null: false
      t.text :reason
      t.datetime :occurred_at, null: false
      t.timestamps
    end
    add_index :order_payment_records, :order_event_id, unique: true
    add_index :order_payment_records, [ :shop_id, :order_id ]
    add_index :order_payment_records, [ :occurred_at, :id ]
    add_foreign_key :order_payment_records, :orders, column: [ :order_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_foreign_key :order_payment_records, :order_events,
      column: [ :order_event_id, :shop_id, :order_id ], primary_key: [ :id, :shop_id, :order_id ],
      name: "fk_order_payment_records_event_identity"
    add_check_constraint :order_payment_records, <<~SQL.squish, name: "order_payment_records_transition_check"
      (action = 'mark_paid' AND from_payment_status = 'pending' AND to_payment_status = 'paid' AND reason IS NULL)
      OR (action = 'correct_payment' AND from_payment_status = 'paid' AND to_payment_status = 'pending' AND reason IS NOT NULL AND length(btrim(reason)) > 0)
    SQL
    add_check_constraint :stock_reservations,
      "actor_id IS NOT NULL OR status IN ('released', 'fulfilled')", name: "stock_reservations_anonymous_only_when_terminal"
    add_check_constraint :stock_movements,
      "actor_id IS NOT NULL OR (stock_reservation_id IS NOT NULL AND movement_type IN ('reservation', 'allocation', 'release', 'fulfillment'))",
      name: "stock_movements_anonymous_only_for_reservation"
  end
end
