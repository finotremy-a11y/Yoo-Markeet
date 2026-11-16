class EnforceProductQuantityConfiguration < ActiveRecord::Migration[8.1]
  def change
    add_check_constraint :products,
      <<~SQL.squish,
        (unit_code IS NULL AND minimum_quantity IS NULL AND quantity_step IS NULL)
        OR (
          unit_code IS NOT NULL AND minimum_quantity > 0 AND quantity_step > 0
          AND (
            (unit_code IN ('piece', 'bunch', 'basket', 'bottle', 'jar', 'bag', 'box', 'dozen')
              AND minimum_quantity = trunc(minimum_quantity) AND quantity_step = trunc(quantity_step))
            OR unit_code IN ('kg', 'g', 'L', 'mL')
          )
        )
      SQL
      name: "products_quantity_configuration_consistency"
  end
end
