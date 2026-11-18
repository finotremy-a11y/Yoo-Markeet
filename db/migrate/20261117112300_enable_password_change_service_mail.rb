class EnablePasswordChangeServiceMail < ActiveRecord::Migration[8.1]
  def up
    remove_check_constraint :service_notification_events, name: "service_notification_events_source"
    add_check_constraint :service_notification_events, <<~SQL.squish, name: "service_notification_events_source"
      (kind = 'stock_low' AND product_inventory_id IS NOT NULL AND email_status <> 'not_applicable') OR
      (kind = 'password_changed' AND product_inventory_id IS NULL AND email_status <> 'not_applicable') OR
      (kind NOT IN ('stock_low','password_changed') AND product_inventory_id IS NULL AND email_status = 'not_applicable')
    SQL
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end
