class AllowSellerExportPdfEvents < ActiveRecord::Migration[8.1]
  def up
    change_kind_constraint(:seller_order_export_events, "seller_order_export_events_kind_check",
      "kind IN ('orders_csv', 'orders_pdf')")
    change_kind_constraint(:seller_professional_customer_export_events, "seller_pro_customer_export_events_kind_check",
      "kind IN ('professional_customers_csv', 'professional_customers_pdf')")
  end

  def down
    change_kind_constraint(:seller_order_export_events, "seller_order_export_events_kind_check", "kind = 'orders_csv'")
    change_kind_constraint(:seller_professional_customer_export_events, "seller_pro_customer_export_events_kind_check",
      "kind = 'professional_customers_csv'")
  end

  private
    def change_kind_constraint(table, name, expression)
      remove_check_constraint table, name: name
      add_check_constraint table, expression, name: name
    end
end
