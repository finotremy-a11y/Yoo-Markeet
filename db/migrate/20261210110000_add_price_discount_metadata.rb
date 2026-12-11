class AddPriceDiscountMetadata < ActiveRecord::Migration[8.1]
  def change
    add_column :product_price_rules, :gross_unit_ht_cents, :bigint
    add_column :product_price_rules, :discount_unit_ht_cents, :bigint
    add_column :product_price_rules, :discount_percent, :decimal, precision: 7, scale: 4
    add_column :order_price_proposals, :new_price_rule, :jsonb

    add_check_constraint :product_price_rules,
      "gross_unit_ht_cents IS NULL OR gross_unit_ht_cents BETWEEN 0 AND 2147483647",
      name: "product_price_rules_gross_unit_ht_cents_check"
    add_check_constraint :product_price_rules,
      "discount_unit_ht_cents IS NULL OR discount_unit_ht_cents BETWEEN 0 AND 2147483647",
      name: "product_price_rules_discount_unit_ht_cents_check"
    add_check_constraint :product_price_rules,
      "discount_percent IS NULL OR discount_percent BETWEEN 0 AND 100",
      name: "product_price_rules_discount_percent_check"
    add_check_constraint :product_price_rules,
      "discount_unit_ht_cents IS NULL OR discount_percent IS NULL",
      name: "product_price_rules_single_discount_check"
    add_check_constraint :product_price_rules,
      "(discount_unit_ht_cents IS NULL AND discount_percent IS NULL) OR " \
      "(gross_unit_ht_cents IS NOT NULL AND " \
      "(discount_unit_ht_cents IS NULL OR discount_unit_ht_cents <= gross_unit_ht_cents))",
      name: "product_price_rules_discount_requires_gross_check"
  end
end
