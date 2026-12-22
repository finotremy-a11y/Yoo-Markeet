class CreateBillingExecutionAuthorizations < ActiveRecord::Migration[8.1]
  def up
    add_index :billing_email_deliveries, [ :id, :shop_id, :billing_document_id ], unique: true,
      name: "index_billing_email_deliveries_document_identity"
    add_index :billing_delivery_reconciliations, [ :id, :shop_id, :billing_email_delivery_id ], unique: true,
      name: "index_billing_reconciliations_delivery_identity"

    create_table :billing_execution_authorizations do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :billing_document_id, null: false
      t.bigint :billing_email_delivery_id, null: false
      t.bigint :predecessor_delivery_id
      t.datetime :created_at, null: false
    end
    add_index :billing_execution_authorizations, :billing_email_delivery_id, unique: true,
      name: "index_billing_execution_authorizations_delivery"
    add_index :billing_execution_authorizations, :predecessor_delivery_id, unique: true,
      name: "index_billing_execution_authorizations_predecessor"
    add_index :billing_execution_authorizations, [ :id, :shop_id, :billing_document_id ], unique: true,
      name: "index_billing_execution_authorizations_identity"
    add_foreign_key :billing_execution_authorizations, :billing_email_deliveries,
      column: [ :billing_email_delivery_id, :shop_id, :billing_document_id ],
      primary_key: [ :id, :shop_id, :billing_document_id ], name: "fk_billing_execution_delivery"
    add_foreign_key :billing_execution_authorizations, :billing_email_deliveries,
      column: [ :predecessor_delivery_id, :shop_id, :billing_document_id ],
      primary_key: [ :id, :shop_id, :billing_document_id ], name: "fk_billing_execution_predecessor"
    add_check_constraint :billing_execution_authorizations,
      "predecessor_delivery_id IS NULL OR predecessor_delivery_id <> billing_email_delivery_id",
      name: "billing_execution_distinct_predecessor"

    create_table :billing_execution_evidences do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :billing_document_id, null: false
      t.bigint :billing_execution_authorization_id, null: false
      t.bigint :billing_email_delivery_id, null: false
      t.bigint :billing_delivery_reconciliation_id, null: false
      t.datetime :created_at, null: false
    end
    add_index :billing_execution_evidences, [ :billing_execution_authorization_id, :billing_delivery_reconciliation_id ],
      unique: true, name: "index_billing_execution_evidence_decision"
    add_index :billing_execution_evidences, :billing_delivery_reconciliation_id,
      name: "index_billing_execution_evidences_reconciliation"
    add_index :billing_execution_evidences, :billing_email_delivery_id,
      name: "index_billing_execution_evidences_delivery"
    add_foreign_key :billing_execution_evidences, :billing_execution_authorizations,
      column: [ :billing_execution_authorization_id, :shop_id, :billing_document_id ],
      primary_key: [ :id, :shop_id, :billing_document_id ], name: "fk_billing_execution_evidence_authorization"
    add_foreign_key :billing_execution_evidences, :billing_email_deliveries,
      column: [ :billing_email_delivery_id, :shop_id, :billing_document_id ],
      primary_key: [ :id, :shop_id, :billing_document_id ], name: "fk_billing_execution_evidence_delivery"
    add_foreign_key :billing_execution_evidences, :billing_delivery_reconciliations,
      column: [ :billing_delivery_reconciliation_id, :shop_id, :billing_email_delivery_id ],
      primary_key: [ :id, :shop_id, :billing_email_delivery_id ], name: "fk_billing_execution_evidence_decision"

    %w[billing_execution_authorizations billing_execution_evidences].each do |table|
      execute "CREATE TRIGGER #{table}_immutable BEFORE UPDATE OR DELETE ON #{table} " \
        "FOR EACH ROW EXECUTE FUNCTION prevent_billing_record_mutation()"
    end
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end
