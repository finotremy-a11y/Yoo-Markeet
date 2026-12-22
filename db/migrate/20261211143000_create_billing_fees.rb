class CreateBillingFees < ActiveRecord::Migration[8.1]
  def up
    create_table :billing_invoice_fees do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :billing_document_id, null: false
      t.bigint :delivery_note_id, null: false
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.string :allocation_key, null: false
      t.bigint :base_cents, null: false
      t.bigint :commercial_cents, null: false
      t.jsonb :data, null: false
      t.timestamps
    end
    add_index :billing_invoice_fees, [ :id, :shop_id, :billing_document_id ], unique: true,
      name: "index_billing_invoice_fee_identity"
    add_index :billing_invoice_fees, [ :billing_document_id, :delivery_note_id, :allocation_key ], unique: true,
      name: "index_billing_invoice_fee_allocation"
    add_index :billing_invoice_fees, [ :billing_document_id, :shop_id, :delivery_note_id ],
      name: "index_billing_invoice_fee_delivery_fk"
    add_foreign_key :billing_invoice_fees, :billing_document_deliveries,
      column: [ :billing_document_id, :shop_id, :delivery_note_id ],
      primary_key: [ :billing_document_id, :shop_id, :delivery_note_id ], name: "fk_billing_invoice_fee_delivery"
    add_check_constraint :billing_invoice_fees, <<~SQL.squish, name: "billing_invoice_fee_content"
      base_cents >= 0 AND commercial_cents >= 0 AND (base_cents > 0 OR commercial_cents > 0)
      AND allocation_key ~ '[^[:space:]]' AND jsonb_typeof(data) = 'object'
    SQL

    create_table :billing_credit_fees do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :billing_document_id, null: false
      t.bigint :original_invoice_id, null: false
      t.bigint :billing_invoice_fee_id, null: false
      t.string :document_kind, null: false, default: "credit"
      t.bigint :base_cents, null: false
      t.bigint :commercial_cents, null: false
      t.jsonb :data, null: false
      t.timestamps
    end
    add_index :billing_credit_fees, [ :billing_document_id, :billing_invoice_fee_id ], unique: true,
      name: "index_billing_credit_fee_unique"
    add_index :billing_credit_fees, [ :billing_document_id, :shop_id, :original_invoice_id, :document_kind ],
      name: "index_billing_credit_fee_document_fk"
    add_index :billing_credit_fees, [ :billing_invoice_fee_id, :shop_id, :original_invoice_id ],
      name: "index_billing_credit_fee_original_fk"
    add_foreign_key :billing_credit_fees, :billing_documents,
      column: [ :billing_document_id, :shop_id, :original_invoice_id, :document_kind ],
      primary_key: [ :id, :shop_id, :original_invoice_id, :kind ], name: "fk_billing_credit_fee_document"
    add_foreign_key :billing_credit_fees, :billing_invoice_fees,
      column: [ :billing_invoice_fee_id, :shop_id, :original_invoice_id ],
      primary_key: [ :id, :shop_id, :billing_document_id ], name: "fk_billing_credit_fee_original"
    add_check_constraint :billing_credit_fees, <<~SQL.squish, name: "billing_credit_fee_content"
      document_kind = 'credit' AND base_cents >= 0 AND commercial_cents >= 0
      AND (base_cents > 0 OR commercial_cents > 0) AND jsonb_typeof(data) = 'object'
    SQL

    %w[billing_invoice_fees billing_credit_fees].each do |table|
      execute "CREATE TRIGGER #{table}_immutable BEFORE UPDATE OR DELETE ON #{table} FOR EACH ROW EXECUTE FUNCTION prevent_billing_record_mutation()"
    end
  end

  def down
    drop_table :billing_credit_fees
    drop_table :billing_invoice_fees
  end
end
