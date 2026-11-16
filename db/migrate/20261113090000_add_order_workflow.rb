class AddOrderWorkflow < ActiveRecord::Migration[8.1]
  def change
    remove_check_constraint :orders, "status = 'submitted' AND payment_status = 'pending'", name: "orders_initial_states_check"
    add_check_constraint :orders,
      "status IN ('submitted', 'accepted', 'preparing', 'ready', 'in_delivery', 'delivered', 'refused', 'cancelled') AND payment_status = 'pending'",
      name: "orders_workflow_states_check"

    create_table :order_cancellation_requests do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :order, null: false
      t.references :requested_by, null: false, foreign_key: { to_table: :users }
      t.string :status, null: false, default: "pending"
      t.timestamps
    end
    add_index :order_cancellation_requests, [ :id, :shop_id, :order_id ], unique: true,
      name: "index_cancellation_requests_on_identity"
    add_index :order_cancellation_requests, :order_id, unique: true, where: "status = 'pending'",
      name: "index_one_pending_cancellation_per_order"
    add_foreign_key :order_cancellation_requests, :orders, column: [ :order_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_check_constraint :order_cancellation_requests, "status IN ('pending', 'accepted', 'denied', 'closed_by_refusal')",
      name: "order_cancellation_requests_status_check"

    create_table :order_events do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :order, null: false
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.bigint :session_id, null: false
      t.references :order_cancellation_request, index: true
      t.string :actor_role, null: false
      t.string :action, null: false
      t.string :from_status
      t.string :to_status, null: false
      t.string :reason_code
      t.text :reason
      t.string :idempotency_key
      t.jsonb :operation, null: false, default: {}
      t.timestamps
    end
    add_index :order_events, [ :order_id, :idempotency_key ], unique: true,
      where: "idempotency_key IS NOT NULL", name: "index_order_events_on_operation_key"
    add_foreign_key :order_events, :orders, column: [ :order_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_foreign_key :order_events, :order_cancellation_requests,
      column: [ :order_cancellation_request_id, :shop_id, :order_id ], primary_key: [ :id, :shop_id, :order_id ],
      name: "fk_order_events_cancellation_identity"
    add_check_constraint :order_events, "actor_role IN ('buyer', 'seller')", name: "order_events_actor_role_check"
  end
end
