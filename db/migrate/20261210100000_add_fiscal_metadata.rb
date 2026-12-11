class AddFiscalMetadata < ActiveRecord::Migration[8.1]
  def change
    add_column :products, :tax_rate_percent, :decimal, precision: 7, scale: 4
    add_column :products, :tax_treatment, :string
    add_column :products, :tax_legal_reference, :text
    add_column :product_price_rules, :price_basis, :string
    add_column :fulfillment_points, :fee_price_basis, :string
    add_column :order_items, :tax_rate_percent, :decimal, precision: 7, scale: 4
    add_column :order_items, :tax_treatment, :string
    add_column :order_items, :tax_legal_reference, :text
    add_column :order_items, :price_basis, :string
    add_column :orders, :fee_price_basis, :string

    [ :products, :order_items ].each do |table|
      add_check_constraint table,
        "tax_rate_percent IS NULL OR (tax_rate_percent >= 0 AND tax_rate_percent <= 100)",
        name: "#{table}_tax_rate_percent_check"
      add_check_constraint table,
        "tax_treatment IS NULL OR tax_treatment IN ('taxable', 'exempt')",
        name: "#{table}_tax_treatment_check"
      add_check_constraint table,
        "tax_treatment IS DISTINCT FROM 'exempt' OR tax_rate_percent IS NULL OR tax_rate_percent = 0",
        name: "#{table}_exempt_tax_rate_check"
    end

    {
      product_price_rules: :price_basis,
      fulfillment_points: :fee_price_basis,
      order_items: :price_basis,
      orders: :fee_price_basis
    }.each do |table, column|
      add_check_constraint table, "#{column} IS NULL OR #{column} IN ('ht', 'ttc')",
        name: "#{table}_#{column}_check"
    end
  end
end
