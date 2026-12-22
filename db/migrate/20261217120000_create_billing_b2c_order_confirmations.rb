require Rails.root.join("lib/billing_isolated_schema_guard")

class CreateBillingB2cOrderConfirmations < ActiveRecord::Migration[8.1]
  def up
    BillingIsolatedSchemaGuard.verify!

    create_table :billing_b2c_order_confirmations do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :order_id, null: false
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.jsonb :snapshot, null: false
      t.binary :content, null: false
      t.bigint :byte_size, null: false
      t.string :sha256, null: false
      t.datetime :created_at, null: false
    end
    add_index :billing_b2c_order_confirmations, [ :order_id, :shop_id ], unique: true,
      name: "index_b2c_order_confirmation_order"
    add_foreign_key :billing_b2c_order_confirmations, :orders, column: [ :order_id, :shop_id ],
      primary_key: [ :id, :shop_id ], name: "fk_b2c_order_confirmation_order"
    add_check_constraint :billing_b2c_order_confirmations, <<~SQL.squish, name: "billing_b2c_confirmation_content"
      jsonb_typeof(snapshot) = 'object' AND byte_size BETWEEN 1 AND 10485760
      AND byte_size = octet_length(content) AND sha256 = encode(sha256(content), 'hex')
    SQL
    execute <<~SQL
      CREATE TRIGGER billing_b2c_order_confirmations_immutable
      BEFORE UPDATE OR DELETE ON billing_b2c_order_confirmations
      FOR EACH ROW EXECUTE FUNCTION prevent_billing_record_mutation()
    SQL
  end

  def down
    BillingIsolatedSchemaGuard.verify!
    if select_value("SELECT EXISTS (SELECT 1 FROM billing_b2c_order_confirmations)")
      raise ActiveRecord::IrreversibleMigration, "B2C order confirmations are in use"
    end

    drop_table :billing_b2c_order_confirmations
  end
end
