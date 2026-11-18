class CreateCommunicationDeliveryReconciliationEvents < ActiveRecord::Migration[8.1]
  def change
    create_table :communication_delivery_reconciliation_events do |t|
      t.references :communication_recipient, null: false, foreign_key: true
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.references :shop, foreign_key: true
      t.string :action, null: false
      t.string :previous_status, null: false
      t.string :resulting_status, null: false
      t.string :reason, null: false, limit: 500
      t.timestamps
    end
    add_index :communication_delivery_reconciliation_events,
      [ :communication_recipient_id, :created_at, :id ], name: "index_communication_delivery_reconciliation_events_for_history"
    add_foreign_key :communication_delivery_reconciliation_events, :communication_recipients,
      column: [ :communication_recipient_id, :shop_id ], primary_key: [ :id, :shop_id ],
      name: "fk_communication_delivery_reconciliation_recipient_shop"
    add_check_constraint :communication_delivery_reconciliation_events,
      "previous_status = 'unknown' AND " \
      "((action = 'confirm_delivered' AND resulting_status = 'sent') OR " \
      "(action = 'replay_confirmed_not_delivered' AND resulting_status = 'pending')) AND " \
      "length(reason) BETWEEN 1 AND 500",
      name: "communication_delivery_reconciliation_event_check"
  end
end
