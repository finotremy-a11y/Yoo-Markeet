class AddOrderFulfillmentAndPaymentTracking < ActiveRecord::Migration[8.1]
  def change
    add_column :orders, :confirmed_fulfillment_at, :datetime
    add_column :orders, :confirmed_fulfillment, :jsonb
    add_column :orders, :fulfillment_confirmation_required, :boolean, null: false, default: false
    change_column_default :orders, :fulfillment_confirmation_required, from: false, to: true

    remove_check_constraint :orders,
      "status IN ('submitted', 'accepted', 'preparing', 'ready', 'in_delivery', 'delivered', 'refused', 'cancelled') AND payment_status = 'pending'",
      name: "orders_workflow_states_check"
    add_check_constraint :orders,
      "status IN ('submitted', 'accepted', 'preparing', 'ready', 'in_delivery', 'delivered', 'refused', 'cancelled') AND payment_status IN ('pending', 'paid')",
      name: "orders_workflow_and_payment_states_check"
    add_check_constraint :orders, <<~SQL.squish, name: "orders_confirmed_fulfillment_check"
      ((confirmed_fulfillment_at IS NULL) = (confirmed_fulfillment IS NULL))
      AND (confirmed_fulfillment IS NULL OR jsonb_typeof(confirmed_fulfillment) = 'object')
      AND (status NOT IN ('submitted', 'refused') OR confirmed_fulfillment_at IS NULL)
      AND (NOT fulfillment_confirmation_required OR status NOT IN ('accepted', 'preparing', 'ready', 'in_delivery', 'delivered') OR confirmed_fulfillment_at IS NOT NULL)
    SQL
  end
end
