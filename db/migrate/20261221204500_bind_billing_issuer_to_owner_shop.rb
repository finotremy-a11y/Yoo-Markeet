class BindBillingIssuerToOwnerShop < ActiveRecord::Migration[8.1]
  def change
    add_foreign_key :billing_issuer_shops, :billing_issuers,
      column: [ :billing_issuer_id, :shop_id ], primary_key: [ :id, :shop_id ],
      name: "fk_billing_issuer_shop_owner"
  end
end
