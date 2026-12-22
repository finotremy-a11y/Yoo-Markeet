class CreateBillingLocalSimulations < ActiveRecord::Migration[8.1]
  def up
    add_index :billing_execution_authorizations, [ :id, :shop_id, :billing_document_id, :billing_email_delivery_id ],
      unique: true, name: "index_billing_execution_authorizations_full_identity"

    create_table :billing_local_simulations do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :billing_document_id, null: false
      t.bigint :billing_email_delivery_id, null: false
      t.bigint :billing_execution_authorization_id, null: false
      t.datetime :created_at, null: false
    end
    add_index :billing_local_simulations, :billing_email_delivery_id, unique: true,
      name: "index_billing_local_simulations_delivery"
    add_index :billing_local_simulations, :billing_execution_authorization_id, unique: true,
      name: "index_billing_local_simulations_authorization"
    add_foreign_key :billing_local_simulations, :billing_execution_authorizations,
      column: [ :billing_execution_authorization_id, :shop_id, :billing_document_id, :billing_email_delivery_id ],
      primary_key: [ :id, :shop_id, :billing_document_id, :billing_email_delivery_id ],
      name: "fk_billing_local_simulation_authorization"
    execute "CREATE TRIGGER billing_local_simulations_immutable BEFORE UPDATE OR DELETE ON billing_local_simulations " \
      "FOR EACH ROW EXECUTE FUNCTION prevent_billing_record_mutation()"
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end
