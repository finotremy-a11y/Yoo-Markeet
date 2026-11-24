class CreateCommunicationDeliveryPauses < ActiveRecord::Migration[8.1]
  def change
    create_table :communication_delivery_pauses do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :communication, null: false, foreign_key: true
      t.references :paused_by, foreign_key: { to_table: :users }
      t.references :resumed_by, foreign_key: { to_table: :users }
      t.string :reason, null: false
      t.datetime :paused_at, null: false
      t.datetime :resumed_at
      t.timestamps
    end

    add_foreign_key :communication_delivery_pauses, :communications,
      column: [ :communication_id, :shop_id ], primary_key: [ :id, :shop_id ],
      name: "fk_communication_delivery_pause_shop"
    add_index :communication_delivery_pauses, :communication_id, unique: true,
      where: "resumed_at IS NULL", name: "index_communication_delivery_pauses_open"
    add_check_constraint :communication_delivery_pauses,
      "reason IN ('permission_withdrawn', 'account_suspended', 'account_closed', 'access_unavailable')",
      name: "communication_delivery_pauses_reason_check"
    add_check_constraint :communication_delivery_pauses,
      "(resumed_at IS NULL AND resumed_by_id IS NULL) OR (resumed_at IS NOT NULL AND resumed_by_id IS NOT NULL AND resumed_at >= paused_at)",
      name: "communication_delivery_pauses_resumption_check"
  end
end
